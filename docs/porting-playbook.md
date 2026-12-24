# Porting playbook

## Order of work

1. **Read the original and write specs.** Several agents read different parts of the Swift source in parallel. Each wrote down names, defaults, limits, error codes, file formats and output text.
2. **List what will not carry over.** Here that was Keychain, `UserDefaults`, Finder Trash and other Apple-only APIs. Decide the replacement for each one before coding.
3. **Draw the package graph.** This port has 12 packages in one direction: `rp_core`, then foundations (`fs`, `settings`, `vcs`, `workflows`), services (`codemap`, `providers`), domain (`context`, `agents`), then `oracle`, `mcp` and `cli`. `bandage.toml` enforces it.
4. **Build from the bottom up, in waves.** Finish and test a layer before starting the ones that use it.
5. **Get one path working end to end early.** A real client call through the real binary finds wiring mistakes that package tests cannot.
6. **Compare with the original, then review, then optimize.** Optimizing before parity means measuring the wrong behavior.
7. **Set up CI in the first push.** See [ci-cd.md](ci-cd.md).

## Parity

Use the shipped original as the reference, not its documentation or your notes.

- `tools/bench/verify_parity.py` starts both programs, sends the same MCP requests and compares the answers. The last recorded run passed 8 of 8 checks (**reported**).
- Compare what the program *sends* as well as what it returns. Capturing prompts at a local LLM proxy showed differences that tool output did not.
- Write down deliberate differences. Otherwise someone will "fix" them later.
- Say how strong each check is. Comparing exact file lines is strong. "Both returned a non-error answer" is weak.
- Count what is really compared. The 8 checks compare 6 of the 32 tools, plus `initialize` and `tools/list`. The other 26 tools are not covered by this script, and 11 of them do not exist in the original's headless mode.

The steps for this repo are in `.agents/skills/rpce-blood-parity/SKILL.md`.

## Splitting work between agents

What worked:

- **One owner per file.** Give each worker a list of directories it may edit.
- **One compiler database per worker:** `blood --db /tmp/blood-<task>.db check pkg/fs`. Workers then do not share `.blood/`.
- **The coordinator changes shared files first.** Manifests and `package.lock` were updated before workers started, and workers were told not to touch them.
- **Put the language rules in every prompt.** Name the Blood version, and state the rules that differ from Rust and Swift.
- **Ask for evidence.** Each report listed the commands run and the pass counts.
- **Run the full gate after merging.** Package checks do not cover callers in other packages.

What did not work: copying or symlinking one package into a temporary workspace. Blood refused it with "outside the current checkout" and "package mount escapes the checkout through a symlink". Use the real checkout, or a full Git worktree.

## Reviews by other models

Two review rounds found real bugs that a passing test suite had missed:

| Bug | Kind |
| :--- | :--- |
| Prompt export could write outside the workspace | Security |
| A user's Anthropic key could be sent to a third-party endpoint | Security |
| Chat ids were joined into paths without validation | Security |
| Recursive glob matching took exponential time on some patterns | Performance |
| New workspaces were not saved, so their ids changed on every call | State |
| Removing a folder left its files selected | State |
| Search filters ran after the result limit, hiding matches | Correctness |
| CRLF line endings and nested indentation were lost in edits | Correctness |

To get useful reviews:

- **Include a short Blood primer.** Models know little Blood. Round one reported valid Blood syntax as a likely compile error. Round two included a primer and had no syntax false positives (**reported**).
- **Include the files that define what the code calls.** Another false positive claimed that functions were missing, when their file had simply not been sent.
- **Use more than one model.** Each found bugs that the other missed.
- **Check each finding in the source, then add a regression test.**

## Using your own tool while building it

Reviewing a real pull request with `rpce-blood` exposed problems that tests did not. The worst one:

1. A model call produced no output until it finished, which took almost 10 minutes.
2. The calling tool gave up after 6 minutes and killed the process.
3. Nothing had been saved, so the call looked as if it had never happened.
4. The agent sent the same expensive request again while the first was still running upstream.

The fixes apply to any long-running command. Save a `running` record before the call starts, stream the response, make the timeout configurable, and report progress on stderr. After a timeout, check whether the work is still running before you retry it.
