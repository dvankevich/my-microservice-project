# Eliminating extra CI commits to `main` with Argo CD Image Updater

> **Language:** English is the canonical version of this guide. Ukrainian: [uk/ARGOCD_IMAGE_UPDATER.md](uk/ARGOCD_IMAGE_UPDATER.md).

This document describes why CI/CD kept making automatic commits to the `main` branch and how that was fixed by introducing **Argo CD Image Updater** with `write-back-method: argocd`.

---

## 1. What the problem was

In the original GitOps cycle, the new Docker image number was passed from Jenkins to Kubernetes by editing the Git repository:

1. A developer ran `git push` to the `main` branch.
2. Jenkins built the image with Kaniko and pushed it to Amazon ECR with the tag `${BUILD_NUMBER}` (for example, `:27`).
3. A separate `git` sidecar container in Jenkins cloned the repository, changed the `image.tag` field in `charts/django-app/values.yaml`, and made an automatic commit `chore(cd): update django-app image tag to 27 [skip ci]` directly to `main`.
4. Argo CD watched changes in `charts/django-app/values.yaml` and updated the Deployment in the cluster.

### Drawbacks of this approach

* **The local `main` branch was constantly out of date:** after every build the developer had to `git pull` before pushing the next commit (otherwise Git rejected the `push` because of a newer commit from Jenkins).
* **Conflicts during team work:** when several developers change the repository at the same time, CI autocommits create extra merge commits or conflicts in `values.yaml`.
* **Cluttered Git history:** technical commits that only change the tag number mix with the meaningful history of code and infrastructure.
* **Need for `[skip ci]` and GitHub write access:** without a `[skip ci]` check in the `Jenkinsfile`, an autocommit started an infinite build loop, and the GitHub token in Jenkins had to be granted `Contents: Read and write`.

---

## 2. Architectural decision

To remove Git writes from CI entirely, responsibilities were split between Jenkins and the **Argo CD Image Updater** controller:

* **Jenkins (CI)** builds the Docker image from `Django/Dockerfile` and publishes it to Amazon ECR. The `main` job sets the tags `${BUILD_NUMBER}` and `latest`. The `dev` and `staging` jobs set `dev-<BUILD_NUMBER>` and `staging-<BUILD_NUMBER>` and do not touch `latest`. Before the build, the pipeline runs Bandit, Gitleaks, Trivy IaC, and Django/Wagtail unit tests. Semgrep, Trivy Image, and DAST are disabled on `dev` until the commit message contains `[with scans]`. Jenkins no longer commits `image.tag` to Git. `git rev-parse` and `git log` remain only to determine the branch and the `[skip ci]` marker.
* **Argo CD Image Updater (CD)** runs inside the EKS cluster (in the `argocd` namespace), polls Amazon ECR every minute, finds the newest numeric tag (`regexp:^[0-9]+$`), and **directly updates the Helm parameters `image.repository` and `image.tag` on the `Application` resource (`django-app`) inside Kubernetes** (`writeBackConfig.method: argocd`).

As a result:
* The file `charts/django-app/values.yaml` on the `main` branch always stays unchanged (`tag: "latest"` as the base value).
* The `main` branch contains **only developer commits**.
* Argo CD syncs manifests from `main`, but while rendering the Helm chart it substitutes the current build number (for example, `29`) written by Image Updater.

---

## 3. What changed in the repository

### A. Simplifying `Django/Jenkinsfile`

* The `git` container was removed from the pod-agent template. The pod now has five containers: `jnlp`, `sast`, `sec-scan`, `kaniko`, `dast`.
* The `Update Chart Tag in Git` stage was removed.
* Current stages: `Verify Environment`, `SAST`, `Secret & IaC Scan`, `Unit Tests`, `Build & Push`, `Container Image Scan`, `DAST`.
* The GitHub Personal Access Token rights in Jenkins were reduced from `Contents: Read and write` to **`Contents: Read-only`**.

### B. Base tag in `charts/django-app/values.yaml`

`charts/django-app/values.yaml` now has a static default that bots no longer change:

```yaml
image:
  repository: 250284066941.dkr.ecr.eu-central-1.amazonaws.com/lesson-5-ecr
  tag: "latest"
  pullPolicy: Always
```

### C. Automatic Amazon ECR authorization via IRSA (`modules/argo-cd/argo_cd.tf`)

The temporary password for the private Amazon ECR registry lasts 12 hours. So that `argocd-image-updater` always has valid credentials without storing static AWS keys:

1. An IAM role `eks-cluster-demo-argocd-ecr-role` was created (via **IRSA** for the `ServiceAccount` `ecr-token-refresher` in the `argocd` namespace) with the permissions `ecr:GetAuthorizationToken`, `ecr:ListImages`, `ecr:DescribeImages`, `ecr:BatchGetImage`, `ecr:GetDownloadUrlForLayer`.
2. An initial `Job` (`ecr-token-init`) and a periodic `CronJob` (`ecr-token-refresh`, schedule `0 */6 * * *`) were added. They use a two-step scheme that avoids extra traffic through the NAT Gateway:
   * An `initContainer` (`public.ecr.aws/aws-cli/aws-cli:latest`) obtains the ECR token and writes it to a shared `emptyDir` volume (`/token/ecr-password`).
   * A `container` (`alpine/kubectl:latest`) creates or updates the `ecr-credentials` secret of type `kubernetes.io/dockerconfigjson` in the `argocd` namespace.

### D. The controller and the `ImageUpdater` CRD (`modules/argo-cd/`)

1. **`modules/argo-cd/image-updater-values.yaml`:** ECR polling is configured with `--interval 1m`, the secret `pullsecret:argocd/ecr-credentials` is attached, and resources are limited (`requests: 25m CPU / 64Mi RAM`, `limits: 100m CPU / 128Mi RAM`) for `t3.small` nodes.
2. **`modules/argo-cd/charts/templates/image-updater.yaml` and `charts/values.yaml`:** an `ImageUpdater` resource was created (`apiVersion: argocd-image-updater.argoproj.io/v1alpha1`):
   * `updateStrategy: "newest-build"` — selects the most recently built image;
   * `allowTags: "regexp:^[0-9]+$"` — for production, only numeric Jenkins build tags (`28`, `29`, ...) are considered, ignoring the floating `latest` tag and prefixed tags from other environments;
   * `writeBackConfig.method: "argocd"` — writes the chosen tag directly into `spec.source.helm.parameters` of the `Application` object (`django-app`) with no commits to Git.
   * `django-app-dev-updater` accepts only `regexp:^dev-[0-9]+$` and writes the tag to the Application `django-app-dev`. `django-app-staging-updater` accepts only `regexp:^staging-[0-9]+$` and writes the tag to `django-app-staging`. Both explicitly set `updateStrategy: newest-build`. The tags `dev-10` and `staging-10` are not semver, and without this strategy the string `dev-9` would be newer than `dev-10`. `namePattern` is a glob on the full name, so `django-app` does not match `django-app-dev`. Jenkins from the `dev` and `staging` branches does not push the `latest` tag. The full environment description is in [`DEV_STAGING.md`](./DEV_STAGING.md).

---

## 4. Diagram of the new CI/CD process

```mermaid
flowchart TD
    Dev(["Developer"]) -->|"1. git push to main"| GitHub[("GitHub (main branch)<br/>No autocommits from CI")]
    GitHub -->|"2. Webhook"| Jenkins["Jenkins (Kaniko Agent)"]
    Jenkins -->|"3. Push :29 and :latest"| ECR[("Amazon ECR<br/>lesson-5-ecr")]

    Updater["Argo CD Image Updater<br/>(poll every 1 min)"] -->|"4. Find a new tag ^[0-9]+$"| ECR
    Updater -->|"5. Write image.tag=29<br/>(write-back-method: argocd)"| ArgoCD["Argo CD Application<br/>(django-app)"]
    ArgoCD -->|"6. Read the chart from main"| GitHub
    ArgoCD -->|"7. Rolling Update in wagtail"| EKS["EKS Deployment<br/>(image: ...:29)"]
```

---

## 5. Commands for checks and diagnostics

* **Check the status of the `ImageUpdater` resource:**
  ```bash
  kubectl get imageupdater -n argocd
  ```

* **Check which tag Image Updater passed to the Argo CD `Application`:**
  ```bash
  kubectl get application django-app -n argocd -o jsonpath='{.spec.source.helm.parameters}'; echo
  ```

* **Check the actual image on the running application `Deployment`:**
  ```bash
  kubectl get deploy django-app-django -n wagtail -o jsonpath='{.spec.template.spec.containers[0].image}'; echo
  ```

* **View `argocd-image-updater` logs:**
  ```bash
  kubectl logs -n argocd -l app.kubernetes.io/name=argocd-image-updater --tail=30
  ```

* **Check the ECR token refresh schedule (`CronJob`):**
  ```bash
  kubectl get cronjob ecr-token-refresh -n argocd
  kubectl get secret ecr-credentials -n argocd
  ```
