# Blood pitfalls

Checked against Blood 0.0.22. The compiler's hints are good, so read the whole message before changing code.

## Look things up first

| Question | Command |
| :--- | :--- |
| What does this function take and need? | `blood show std.sys.Fs.write_atomic` |
| What exists on this type? | `blood map --sig 'verify.*'` |
| How does this topic work? | `blood guide list`, then `blood guide ownership` |
| What does this error code mean? | `blood guide traps` |

Names that agents guessed and that do not exist: `std.simd.u8x16.eq` (use `==`), `std.rt.monotonic_ns` (use `std.sys.Clock.now`), `std.sys.Clock.Fake` (use `Clock.Fixed` or `Clock.Test`) and `.count_ones` on `u32`.

## Habits from Rust and Swift that Blood refuses

| You write | Blood wants |
| :--- | :--- |
| `let mut x = 0` | `let x = 0`; locals can already be changed |
| `/* comment */` | `//`, or `///` directly above a definition with no blank line |
| `fn get(self: A)` | Any other name, such as `a: A` |
| `let x = .None` | `Option<T>.None`, or a type on the binding; a leading dot needs an expected type |
| A source file called `workspace.blood` | Another name; it is always read as the workspace manifest. This repo uses `workspaces.blood` |
| `blood fmt` | Nothing yet; there is no formatter |

## The refusals we hit most

These are listed roughly by how often they appeared in the porting transcripts.

| Code | Usual cause | Fix |
| :--- | :--- | :--- |
| `service_wiring` | A function uses files, clock or network without saying so | Add `needs { ... }` to it and to its callers |
| `service_wiring` on a dependency | The dependency was not granted access | Set `caps` or `allow_ffi: true` on its `Dep`, or add a `Grant` for an indirect one |
| `dot_call`, `unbound_name` | A guessed name, or a function in another package without its prefix | `blood show`; write `rp_mcp.name` |
| `moved_read_param` | A plain parameter is borrowed, but you stored or returned it | Take `move x: T`, or `.clone()` it |
| `convention_mismatch` | The callee keeps the value and you passed a view | Pass `move`, or `.clone()` |
| `use_after_move` | The value was used after being given away | Clone before the move, or reorder |
| `view_escapes` | Returning a view of something that dies or belongs to a buffer | Return an owned value, or let the caller own the buffer |
| `live_view` | Changing a value while a view of it is still in use | Finish with the view first |
| `linear_not_consumed` | A `TempDir` or file handle was never closed | `defer tmp.close_quiet()` straight after creating it |
| `sealed_field_read` | Reading a private field such as `tmp.path` | Call the method: `tmp.path()` |
| `unhandled_failure` | One of the errors a call can raise is not handled | Add it to `fails`, or `catch` it |
| `non_exhaustive_match` | A `catch` misses an error type | Handle every type; `read_text` raises both `IoError` and `Malformed` |

Fix the first error first. Later ones are often caused by it.

## Capabilities

- Declare the smallest `caps` in each `package.blood`. A pure package should not be able to reach the network.
- Adding `http` also needs grants for `schedule`, `tls` and `tls.io`. Run `blood pkg add http --dry-run` to print the exact lines.
- In a workspace, `grants` belong in `workspace.blood`.
- Adding a `needs` deep in the code spreads to every caller, including test helpers. Decide early which layers may do I/O.

## Errors

- Do not turn every failure into "missing". Loading a corrupt settings file as if it were absent, then saving, destroys the user's data. Keep missing, corrupt and unreadable separate.
- Refuse files written by a newer version of the program.
- `blood lint` flags empty `catch` arms (`empty_catch_swallow`). If ignoring the error is right, make that visible in the code.

## State shared between processes

An MCP server and several CLI calls can use the same state directory at once.

- `write_atomic` prevents half-written files. It does not prevent lost updates.
- Take the lock, load, change, save, then release. `manage_selection_at` in `pkg/context/selection.blood` does this.
- Put the lock inside the one function that everyone calls. The race existed because one caller did its own load and save.
- Lock files need an owner. See the lock entry in [known-gaps.md](known-gaps.md).

## Paths and text

- Check that a path is inside the workspace when you *use* it, not only when you store it. Stored state can be stale or edited.
- Compare whole path components. `/repo-other` is not inside `/repo`.
- Split streams on bytes and decode complete lines. Decoding each chunk breaks characters that span two chunks.
- Preserve CRLF and a leading byte order mark in user files.
- Linux file names are case-sensitive. A macOS-only test run will not show the difference.

## Lints worth acting on

`needless_clone`, `clone_in_loop`, `empty_catch_swallow` and `unused_local` pointed at real problems. `swappable_str_params` is advice, but a function with five `str` parameters in a row is easy to call wrongly. A named struct fixes it.
