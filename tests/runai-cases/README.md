# Run:ai case tests

Scripted acceptance cases for Run:ai on the hosted child (phase 5). Each case runs in one `op run` against the live child and writes its log to stdout and its log and screenshots to a new directory per run.

## Layout

- `lib/child-run.sh` opens a SOCKS forward through the jumphost, gets the child kubeconfig in memory from the mothership, defines `K` (kubectl on the child), loads the site values and sources a case script.
- `lib/site.sh` reads the site values from the phase 5 tofu outputs: `runai_url`, `runai_ingress_ip`, `runai_admin_user` and `msr_fqdn`. Each can be set in the environment instead (`RUNAI_URL`, `RUNAI_IP`, `RUNAI_ADMIN_USER`, `MSR_FQDN`).
- `lib/runai-api.sh` holds the Run:ai API helpers. Requests go to the ingress IP and are verified against the site CA.
- `lib/shots.py` takes the screenshots: Playwright with Chromium, the certificate pinned by its SPKI hash (`lib/spki.sh`).
- `case5/` holds case 5.

## Case 5: workspace with Jupyter and VS Code

Sections:

- **A.** Builds the workspace image (Jupyter PyTorch base plus code-server), pushes it to MSR and signs it with the cosign key. Skipped when `WS_REF` names an image that is already signed.
- **B.** Creates project `team-ws` with 0.5 GPU and an idle GPU limit of 300 s for interactive workloads. The limit is set for both the non-preemptible and the preemptible case, because runtime-rules treats workspaces submitted through the API as preemptible.
- **C.** Creates workspace `ws1` (0.5 GPU) with tool URLs for Jupyter and VS Code and records the sidecar and URL details.
- **D.** Runs a GPU script in the workspace, then waits for Run:ai to stop the idle workspace and records the events.
- **E.** Downloads the Run:ai CLI and runs it in the workspace (best effort).

The case needs host-based tool URLs (Run:ai `subdomainSupport`, set in `tofu/5-services`). code-server serves only from `/`, so the case stops if the tool URLs are path-based.

### Run

```bash
task runai:case5 -- <results dir>                      # with an image build (section A)
WS_REF=<msr host>/runai/workspace-jupyter-code-server@sha256:<digest> task runai:case5 -- <results dir>
```

Before a run with section A:

- `case5/image/ws-build-local.sh` builds the code-server layer and the image tarball locally. It needs `crane` and no credentials.
- `case5/image/wspush/build.sh` builds `wspush`, which pushes the layer or the image through the SOCKS forward. It needs Go.
- `cosign` must be on `PATH`.

Section A reads the MSR push login, the CA and the cosign key from 1Password, for that run only.

Each run writes to its own directory, `<results dir>/run-<YYYYMMDD-HHMMSS>`: the screenshots and `run.log`, a copy of the output with tokens and passwords masked by `lib/log-filter.sed`. Earlier runs stay as they are.

Scratch files go to `WORK` (default `$TMPDIR/runai-cases`).

### Offline test

`task test` runs `case5/test/dryrun.sh` and `case5/test/run-test.sh`. The dry run runs the whole case with kubectl, the Run:ai API, cosign, wspush and the screenshots mocked, and needs no cluster, network or credentials. `run-test.sh` checks that each run gets its own results directory and a masked `run.log`.
