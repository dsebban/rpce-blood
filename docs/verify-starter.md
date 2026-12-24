# A starter package for `verify`

This small package has a layer test, a comparison test, a property test, a proved model, a planted bug and a conformance test. All six tests pass on Blood 0.0.22.

Create an empty directory with these three files, then run:

```sh
blood pkg lock && blood pkg fetch
blood test
```

## `package.blood`

```blood
Package {
    name: "demo"
    caps: [.Fs]
    test_deps: [
        Dep { name: "verify", source: .Blood }
    ]
}
```

## `demo.blood`

```blood
namespace demo

/// Error type shared by the package.
@derive(std.Eq, std.Show)
pub enum LoadError {
    Missing
    Corrupt
}

/// Read a settings file, separating "missing" from "corrupt".
pub fn load(path: str) -> str needs { std.sys.Fs } fails { LoadError } {
    try {
        std.sys.Fs.read_text(path)?
    } catch {
        std.sys.IoError { kind, .. } => {
            if kind == std.sys.IoKind.NotFound { fail LoadError.Missing }
            fail LoadError.Corrupt
        }
        std.Malformed { .. } => fail LoadError.Corrupt
    }
}

/// Fast implementation under test.
pub fn count_newlines(text: str) -> u64 {
    let b: [u8] = text
    let n: u64 = 0
    for i in 0..b.len() {
        if b[i] == '\n' { n += 1 }
    }
    n
}
```

## `demo_tests.blood`

```blood
namespace demo

test "load separates missing from present" {
    provide { std.sys.MemFs } {
        std.sys.Fs.make_dir_all("/state")?
        let missing = try load("/state/a.json")
        assert missing is .Err(.Missing)
        let body: [u8] = "{}"
        std.sys.Fs.write_atomic("/state/a.json", body)?
        assert load("/state/a.json")? == "{}"
    }
}

priv fn gen_text(mut t: std.Tape) -> str {
    let n = t.uint_span(0u64, 40u64)
    let out = std.bytes.Bytes.with_capacity(n)
    for _ in 0..n {
        let ch: u8 = if t.pick(4u64) == 0u64 { '\n' } else { 'a' }
        out.push_byte(ch)
    }
    out.into_str_lossy()
}

/// Deliberately simple reference implementation.
priv fn ref_count(text: str) -> u64 {
    text.split("\n").len() - 1
}

test "count_newlines matches the reference" {
    verify.compare<str, u64>(
        .{ name: "newlines_vs_ref", seed: 7u64, trials: 300u64, shrink_replays: 256u64 },
        { mut t: std.Tape => gen_text(mut t) },
        { s: str => count_newlines(s) },
        { s: str => ref_count(s) },
    )
}

test "appending a newline adds one" {
    verify.property(.{ name: "newline_append", seed: 11u64, trials: 300u64 }) { mut t =>
        let s = gen_text(mut t)
        count_newlines("${s}\n") == count_newlines(s) + 1
    }
}

// A tab strip must always keep at least one tab.
@derive(std.Eq, std.Hash, Copy)
priv struct Tabs { count: u8 }

@derive(std.Eq, std.Hash, Copy)
priv enum TabAct { Open, Close }

@derive(Copy)
priv enum TabBug { None, AllowZero }

@derive(Copy)
priv struct TabModel { bug: TabBug }

impl verify.Model<Tabs, TabAct> for TabModel {
    fn init(_m: Self, mut out: Vec<Tabs>) { out.push(Tabs { count: 1u8 }) }

    fn actions(_m: Self, _s: Tabs, mut out: Vec<TabAct>) {
        out.push(.Open)
        out.push(.Close)
    }

    fn step(m: Self, s: Tabs, a: TabAct) -> Option<Tabs> {
        match a {
            .Open => {
                if s.count >= 3u8 { return .None }
                .Some(Tabs { count: s.count + 1u8 })
            }
            .Close => {
                let floor: u8 = if m.bug is .AllowZero { 0u8 } else { 1u8 }
                if s.count <= floor { return .None }
                .Some(Tabs { count: s.count - 1u8 })
            }
        }
    }

    fn check(_m: Self, s: Tabs, mut out: Vec<verify.FailureId>) {
        if s.count == 0u8 {
            out.push(verify.FailureId.invariant("tab", .Custom("zero_tabs")))
        }
    }
}

impl verify.Named<TabAct> for TabModel {
    fn action_name(_m: Self, a: TabAct) -> str {
        match a {
            .Open => "open"
            .Close => "close"
        }
    }
}

test "tab model is proved" {
    let sp = verify.spec<TabModel, Tabs, TabAct>(TabModel { bug: .None })
    let found = sp.try_explore(.{ name: "tabs", deadlock: true })
    found.verdict.assert_proved()
    assert found.space.states_len() == 3u64
}

test "tab model catches the injected bug" {
    let sp = verify.spec<TabModel, Tabs, TabAct>(TabModel { bug: .AllowZero })
    verify.assert_all_break([
        verify.breaks(
            "AllowZero",
            sp.try_explore(.{ name: "tabs" }).verdict,
            op: .Some("tab"),
            kind: .Some(.Custom("zero_tabs")),
        ),
    ])
}

// The real implementation, driven through the same actions.
priv struct RealTabs { names: Vec<str> }

impl verify.Sut<Tabs, TabAct> for RealTabs {
    fn reset(mut r: Self) { r.names = ["Main"] }

    fn apply(mut r: Self, a: TabAct) fails { verify.Refused } {
        match a {
            .Open => {
                if r.names.len() >= 3 { fail verify.Refused {} }
                r.names.push("Tab")
            }
            .Close => {
                if r.names.len() <= 1 { fail verify.Refused {} }
                r.names.truncate(r.names.len() - 1)
            }
        }
    }

    fn observe(r: Self) -> Tabs { Tabs { count: r.names.len().to_u8() } }
}

test "real tabs conform to the model" {
    let sp = verify.spec<TabModel, Tabs, TabAct>(TabModel { bug: .None })
    let space = sp.explore(.{ name: "tabs", deadlock: true })
    let sut = RealTabs { names: ["Main"] }
    sp.conform(space, mut sut, .{ name: "tabs" })
}
```

## See it fail

A test that you have never seen fail proves little. Try each of these, then undo it:

| Change | What fails |
| :--- | :--- |
| In `count_newlines`, start the loop at `1` | The comparison test, with a one-character input and a replay token |
| In `RealTabs.apply`, change `<= 1` to `== 0` | The conformance test: "tabs and its code disagree on close" |

The second change breaks only the real code. The model's own proof still passes, which is why the conformance test matters.
