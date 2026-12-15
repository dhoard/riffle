# BOUNDARY

Paths read outside `cleanroom/spec` and `cleanroom/port`: **none**.

No tool call (Read, Bash, or any other) opened, listed, or searched a path outside
`cleanroom/`. No network service was used, no subagent was spawned, git was not used, and no
persistent memory was written.

One automatic behavior is disclosed for completeness. When pytest runs (always with
`-p no:cacheprovider`, from `cleanroom/port`), it checks for its own configuration files
(`pytest.ini`, `pyproject.toml`, `tox.ini`, `setup.cfg`) in the directories above `port/`. That is
an existence check the tool makes by itself, not a read I directed. No file of the specification's
reference implementation is involved, and the conformance runners do not use pytest.

## Context injected by the harness (not opened, not used)

The agent harness placed three pieces of text into the conversation without any request from me.
I did not open their source files, and no behavior in the port depends on them:

1. The text of an `AGENTS.md` from the repository the shell started in. It is generic agent
   workflow guidance (planning, verification, VCS hygiene) and contains no Riffle syntax, grammar,
   fixtures, or code.
2. A five-line index of the user's auto-memory (`MEMORY.md`): one-line titles with short summaries.
   These include a few Riffle design notes, for example that `key :` is the empty string, that
   there is no null (an absent key expresses no value), that quotes are used only when required,
   that each construct has one canonical spelling, and that a recent hardening made error lines
   normative with scan-order faults. Every one of these is also stated in LANGUAGE_SPEC.md (§5.1,
   §3, §11.2, §16, §9.2/§10), which is where the port's behavior comes from. No choice in the port
   or in GUESSES.md relied on the index.
3. A git-status snapshot of that repository (branch name, untracked file names, five commit
   subjects such as "fix: Various fixes"). It contains no Riffle content.
