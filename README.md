# Training: Kargo & Argo Rollouts

Hands-on workshop on progressive delivery with Argo Rollouts (canary with Gateway API traffic shifting) and Kargo (promotion across dev / preprod / prod).

## Layout

| Path                            | Content                                                                                   |
| ------------------------------- | ----------------------------------------------------------------------------------------- |
| `app/`                          | Go demo app: shows its version and color, exposes Prometheus metrics, can fail on purpose |
| `app/config.go`                 | The knobs you change for each release (`Color`, `ErrorRate`)                              |
| `gitops/chart/`                 | Helm chart deploying the app (Deployment, Service, HTTPRoute) and a load generator        |
| `gitops/envs/<env>/values.yaml` | Values of each environment (dev, preprod, prod)                                           |
| `argocd/applicationset.yaml`    | One Argo CD Application per environment, tracking the `stage/<env>` branches              |
| `kargo/`                        | Kargo resources to complete (Project, Warehouse, PromotionTask, Stages)                   |
| `rollouts/`                     | Rollout and AnalysisTemplate skeletons to complete                                        |
| `solutions/`                    | Reference solutions                                                                       |
| `.github/workflows/app.yaml`    | Tests the app and pushes a multi-arch image to GHCR on `vX.Y.Z` tags                      |
| `cluster-setup/`                | Scripts to create a local cluster and install the tools                                   |

## Setting up the cluster

Prerequisites: Docker, `kubectl`, `helm` and, for the default setup, [`kind`](https://kind.sigs.k8s.io). Give Docker at least 6 GB of RAM.

```bash
cd cluster-setup
./create-cluster.sh   # kind cluster "workshop", Gateway on host port 80
./install-tools.sh    # cert-manager, Envoy Gateway, Argo CD, Argo Rollouts, Prometheus, Kargo
```

`create-cluster.sh` accepts `CLUSTER_NAME` and `HTTP_PORT` (if port 80 is taken: `HTTP_PORT=8080 ./create-cluster.sh`).

Once installed, every UI is exposed through the shared Envoy Gateway `eg` (namespace `envoy-gateway-system`):

| UI         | URL                         | Credentials       |
| ---------- | --------------------------- | ----------------- |
| Argo CD    | http://argocd.localhost     | `admin` / `admin` |
| Kargo      | http://kargo.localhost      | password `admin`  |
| Prometheus | http://prometheus.localhost |                   |

`*.localhost` resolves to `127.0.0.1` in Chrome and Firefox; with another browser or `curl`, add the names to `/etc/hosts` or use `curl -H 'Host: argocd.localhost' http://127.0.0.1`.

## The demo app

| Endpoint              | Description                                                                                           |
| --------------------- | ----------------------------------------------------------------------------------------------------- |
| `/`                   | Web UI polling `/api/info`: one colored square per request, to see the traffic split between versions |
| `/api/info`           | `{"version", "color", "hostname"}`; returns HTTP 500 for a fraction `ErrorRate` of requests           |
| `/metrics`            | Prometheus metrics: `http_requests_total{handler,code}`, `http_request_duration_seconds`              |
| `/healthz`, `/readyz` | Probes, always OK, so a broken version is only caught by the canary analysis                          |

**(Optional)** Run it locally:

```bash
cd app && go run -ldflags "-X main.version=0.0.1" .
```

## Releasing a new version

```bash
git tag v1.1.0 && git push origin v1.1.0
```

The workflow pushes `ghcr.io/<owner>/<repo>/demo-app:1.1.0` (linux/amd64 + linux/arm64).

## Part 0: Setup your repository

### 1. Create your own private repository (not a fork)

You will work in a **private repository of your own** (do not use the *Fork* button). Instead, create an empty private repository and push a copy of this one into it. The repository must be named `training-kargo-argo-rollout`.

1. On GitHub, create a new repository named `training-kargo-argo-rollout`, **Private**. Or with the GitHub CLI, from the clone below: `gh repo create training-kargo-argo-rollout --private`.
2. Clone this repository, then point it to your own repository and push:

   ```bash
   git clone https://github.com/padok-team/training-kargo-argo-rollout.git
   cd training-kargo-argo-rollout
   export GITHUB_USER=<your-github-user>   # in lowercase
   git remote set-url origin https://github.com/${GITHUB_USER}/training-kargo-argo-rollout.git
   git push -u origin main
   ```

3. GitHub Actions is enabled by default on a new repository: check the *Actions* tab. The workflow only runs on `app/**` changes and on `vX.Y.Z` tags.

### 2. Create a personal access token (PAT)

Argo CD (to read the repository) and Kargo (to read it **and** push the `stage/<env>` branches) both need to authenticate against your private repository. One token is enough for both.

1. Go to <https://github.com/settings/personal-access-tokens/new> (*Settings > Developer settings > Personal access tokens > Fine-grained tokens*).
2. Fill in:
   - **Token name**: `training-kargo`
   - **Expiration**: as you wish (7 days is enough for the workshop)
   - **Resource owner**: your user
   - **Repository access**: *Only select repositories* > `training-kargo-argo-rollout`
   - **Repository permissions**: `Contents: Read and write` (*Metadata: Read-only* is added automatically)
3. Click *Generate token* and copy it right away (it is only displayed once):

   ```bash
   export GITHUB_TOKEN=<your-token>
   ```

### 3. Give the cluster access to your repository

You need to create 2 Secrets, one for each tool (Argo CD and Kargo)

- **Argo CD** discovers repository credentials in its own namespace, from Secrets labelled `argocd.argoproj.io/secret-type=repository`:

  ```bash
  kubectl -n argocd create secret generic repo-training-kargo \
    --from-literal=type=git \
    --from-literal=url=https://github.com/${GITHUB_USER}/training-kargo-argo-rollout.git \
    --from-literal=username=${GITHUB_USER} \
    --from-literal=password=${GITHUB_TOKEN}
  kubectl -n argocd label secret repo-training-kargo argocd.argoproj.io/secret-type=repository
  ```

  Check in Argo CD (*Settings > Repositories*) that the repository shows a *Successful* connection status.

- **Kargo** can read *global* credentials from the `kargo-shared-resources` namespace, from Secrets labeleed `kargo.akuity.io/cred-type=git`:

  ```bash
  kubectl -n kargo-shared-resources create secret generic github \
    --from-literal=repoURL=https://github.com/${GITHUB_USER}/training-kargo-argo-rollout.git \
    --from-literal=username=${GITHUB_USER} \
    --from-literal=password=${GITHUB_TOKEN}
  kubectl -n kargo-shared-resources label secret github kargo.akuity.io/cred-type=git
  ```

### 4. Release a first version and make the image pullable

1. `git tag v1.0.0 && git push origin v1.0.0`, then wait for the *app* workflow to succeed (*Actions* tab). It pushes `ghcr.io/${GITHUB_USER}/training-kargo-argo-rollout/demo-app:1.0.0`.
2. The container registry of a private repository is private too, and the cluster has no credentials to pull it. For this workshop, **make it public**: *your profile > Packages > demo-app > Package settings > Danger Zone > Change visibility > Public*.

### 5. Put your GitHub user name in the manifests

```bash
grep -rl '<github-user>' argocd kargo | xargs sed -i.bak "s/<github-user>/${GITHUB_USER}/g" && find . -name '*.bak' -delete
git commit -am "chore: set github user" && git push
```

## Part 1: promoting with Kargo

### How it works

```
 tag vX.Y.Z ──> GHCR image ──┐
                             ├──> Warehouse ──> Freight ──> dev ──> preprod ──> prod
 main: gitops/ ──────────────┘                              auto     auto      manual
```

- The **Warehouse** produces a new **Freight** when a new image tag (semver) or a new commit touching `gitops/` appears.
- Promoting a Freight to a **Stage** renders the Helm chart with the values of that environment and the image of the Freight (`helm template`), commits the result to the `stage/<env>` branch, then asks Argo CD to sync the matching Application.
- `main` keeps the *source* (chart + values); the `stage/<env>` branches hold the *rendered* manifests: what you read there is exactly what runs in the cluster.
- A Freight can only be promoted to preprod (resp. prod) once it has been verified in dev (resp. preprod).

### Exercise

1. Deploy the ApplicationSet (it is provided):

   ```bash
   kubectl apply -f argocd/applicationset.yaml
   ```

   The three Applications show an error until Kargo creates their branch: this is expected.

2. Create the Kargo Project (its credentials are already available through the global Secret):

   ```bash
   kubectl apply -f kargo/project.yaml
   ```

3. Complete the `TODO`s in `kargo/`, then apply them: `kubectl apply -f kargo/`.
4. Open http://kargo.localhost: the Freight `1.0.0` should go through dev and preprod on its own. Promote it to prod manually from the UI.
5. What happens on your Git repository when a Freight is promoted through the stages? What do you see in Argo CD UI and your cluster?
6. Open http://demo-app-dev.localhost, change `Color` in `app/config.go`, release `v1.1.0` and watch it being promoted.

Troubleshooting:

- Warehouse in error `authentication required` or `repository not found`: the Kargo Secret (in `kargo-shared-resources`) is missing, mislabelled, or the token does not cover the repository or lacks *Contents*. Check with `kubectl -n kargo-shared-resources get secret github --show-labels`.
- Promotion fails on `git-push` with a 403: the token is read-only. Regenerate it with *Contents: Read and write*.
- Application in `ComparisonError` / `authentication required` while the branch `stage/<env>` exists: the Argo CD Secret is missing or its `url` does not exactly match the `repoURL` of the ApplicationSet (including `.git`).
- Pods in `ImagePullBackOff`: the package is still private (see step 4 of Part 0).

## Part 2: canary with traffic shifting

So far, a new version replaces the old one in one go (Deployment rolling update). You will now replace the Deployment by an Argo Rollouts `Rollout` that sends a growing share of the traffic to the new version: 10%, 25%, 50%, 75%, then 100%.

```
                                        ┌─ weight 90 ──> Service demo-app-stable ──> stable pods (v1.1.0)
Envoy Gateway ──> HTTPRoute demo-app ───┤
                                        └─ weight 10 ──> Service demo-app-canary ──> canary pods (v1.2.0)
                       ▲
                       └── weights changed step by step by Argo Rollouts (Gateway API plugin)
```

The chart already contains a small load generator (`loadgen`) sending ~10 requests per second through the Gateway, so the traffic split applies even with no browser open.

### Exercise

All the changes happen in `gitops/chart/`:

1. Copy `rollouts/rollout.yaml` to `gitops/chart/templates/`, delete `templates/deployment.yaml` and complete the `TODO`s (Rollout kind, stable/canary Services, traffic routing, steps).
2. Replace the `demo-app` Service by two Services, `demo-app-stable` and `demo-app-canary`, with the same selector.
3. Make the HTTPRoute send the traffic to these two Services, with an explicit `weight` on each backend (100 for stable, 0 for canary).
4. Commit and push to `main`. The Warehouse produces a new Freight (same image, new chart commit): watch it go through dev and preprod, then promote it to prod. Argo CD removes the old Deployment.
5. Change `Color` in `app/config.go`, release a new version and open http://demo-app-dev.localhost: the squares change color progressively. Follow the steps in the *Rollout* tab of the Application in Argo CD.

Good to know:

- Argo CD is configured to ignore the HTTPRoute weights (`ignoreDifferences` in `argocd/applicationset.yaml`): Argo Rollouts owns them during a canary.
- A Freight is *verified* in a Stage once the Application is healthy, i.e. once the canary is over. Preprod only receives it then.

## Part 3: automatic rollback

A canary is only useful if a bad version is detected *before* it gets all the traffic. You will add an analysis that measures the error rate of the canary pods in Prometheus and aborts the rollout when it is too high.

### Exercise

1. Copy `rollouts/analysistemplate.yaml` to `gitops/chart/templates/` and complete it. Try your query first in http://prometheus.localhost.
2. In the Rollout, run this analysis in the background from the first step (`strategy.canary.analysis`), passing it the pod-template-hash of the canary pods.
3. Commit, push and let Kargo promote this new chart.
4. Ship a broken version: set `ErrorRate = 0.5` in `app/config.go` and change `Color` to red, release it.
5. Watch in dev: the canary starts, the analysis fails, the Rollout is **aborted** and all the traffic goes back to the stable version (red squares appear, then vanish).
6. Watch Kargo UI, is this Freight promoted to the next environment?
7. Fix the bug by lowering the `ErrorRate` to an acceptable value, release again, and check that the new version goes all the way to prod.

Stuck?

- **Prometheus**: evaluate the `http_requests_total` metric over a rate interval, you want to calculate the error rate of the canary pods (5xx HTTP errors, you can select canary pod with their template hash). In a real production setup, you cannot have 0% error rate, ask yourself what error rate is acceptable.

## Going further

- [Stage verification](https://docs.kargo.io/user-guide/how-to-guides/verification): Kargo can run Argo Rollouts AnalysisTemplates itself after a promotion (smoke tests, metrics...).
- Blue/green: try `strategy.blueGreen` with a preview Service and a manual promotion.
