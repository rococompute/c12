# Agora startup validation

Implementation: `c12-v1.8.1`, alongside Agora `main`. C12's existing `main`
has a different, unreleased upstream base; this change does not merge that
base into the installed 1.8.1 fork.

Completed checks:

- `sh scripts/test-agora-service-client.sh`: 24 runtime checks, including
  native configuration, Finder's tool PATH, versioned catalog validation,
  stable view keys, typed descriptor serialization, registry identity,
  read-only command construction, separated agent/node streams, legacy
  descriptor decoding, a real subprocess client and shell quoting.
- Agora `python3 test/desktop.py`: 13 checks. Six concurrent clients create
  exactly one service; subsequent callers reuse it. Retained participants
  are catalogued without capabilities; viewers follow replacement logs;
  closing them leaves the service running. Native Markdown plans are created
  without starting agents, and the two log streams stay separate.
  Report: `../agora/.agora/desktop-1795217795090783000/report.json`.
- Agora `scripts/check`: the existing 47 adapter checks and 44 kernel policy
  examples pass with the desktop commands compiled in.
- C12's full Release application builds for native arm64 under
  `scripts/with-build-lock.sh`. The universal incremental attempt encountered
  an x86_64 SwiftDriver failure without a diagnostic; that architecture is not
  certified by this validation. Existing Ghostty/browser warnings remain.

The isolated live test uses a separately signed bundle, its own socket and
preferences, a real retained/stopped model-free Pantheon market, and a private
Agora registry. All 28 live checks pass, including automatic creation of
the Agora group with a backend and one combined market workspace; selection of an ungrouped home terminal;
the **Agora backend** workspace and **Agora service** tab names; live terminal
output; a native `plan.md` panel on the left, four participant areas in cmux's
two-row arrangement on the right, two correctly ordered tabs per agent with
the agent selected, and live plan-file updates; duplicate prevention;
native workspace/group/panel identity reuse after a
restart and preferences-cache loss; and restored terminals following new
output. C12 leaves the service running, and stopped markets stay stopped.
No model calls are made. Report:
`.build/agora-startup-1795217864936622000/report.json`.

The disclosure renderer passes all 77 offline browser scenarios, including
nested Markdown, keyboard toggling, live fold-state retention, heading/find/
source navigation into closed folds, and inert hostile HTML. The suite reports
zero console errors and zero network requests. Evidence:
`/tmp/c12-markdown-details-evidence/results.json`.

The earlier locked-display blocker is resolved. An unlocked display is still
required for Ghostty terminal allocation. To rerun:

```sh
python3 tests/agora_startup.py --app "$HOME/Library/Developer/Xcode/DerivedData/c12-release/Build/Products/Release/c11.app"
```

This checks native group/workspace ID reuse even after deleting only the
test bundle's preferences binding, then verifies that restored observer
terminals follow newly appended output. It makes no model calls and never
targets the installed C12/C11 app.

The earlier integration baseline is installed at `/Applications/c12.app`.
The combined market layout has been built and tested in the isolated app;
installing it requires an explicit C12 restart. The pre-integration app is preserved under
`.build/c12-before-agora-1795159979990651000.app` for rollback.
