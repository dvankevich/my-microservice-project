# dev and staging environments

> **Language:** English is the canonical version of this guide. Ukrainian: [uk/DEV_STAGING.md](uk/DEV_STAGING.md).

A push to the `dev` branch builds an image and deploys it to `https://django-app-dev.dvankevich.pp.ua`. A push to `staging` does the same for `https://django-app-staging.dvankevich.pp.ua`. Production (`main` → `https://django-app.dvankevich.pp.ua`) stays at 2–6 replicas with HPA.

Argo CD reads the manifests of all three environments from the `main` branch. The branch selects only the code in the image and the tag prefix. A separate chart is not maintained for `dev` or `staging`; otherwise Ingress and environment variables would drift from `main`.

## What goes where

| | prod | dev | staging |
| --- | --- | --- | --- |
| Jenkins job | `django-wagtail-ci` | `django-wagtail-ci-dev` | `django-wagtail-ci-staging` |
| Branch | `main` | `dev` | `staging` |
| Tags in ECR `lesson-5-ecr` | `:<number>` and `:latest` | `:dev-<number>` | `:staging-<number>` |
| Image Updater | `django-app-updater`, `regexp:^[0-9]+$` | `django-app-dev-updater`, `regexp:^dev-[0-9]+$` | `django-app-staging-updater`, `regexp:^staging-[0-9]+$` |
| Application | `django-app` | `django-app-dev` | `django-app-staging` |
| Namespace | `wagtail` | `wagtail-dev` | `wagtail-staging` |
| Values | `values.yaml` | `values.yaml` + `values-dev.yaml` | `values.yaml` + `values-staging.yaml` |
| Replicas | 2, HPA 2–6 | 1, no HPA | 1, no HPA |
| Service | `LoadBalancer` | `ClusterIP` | `ClusterIP` |
| Database on RDS `wagtail-db` | `wagtail` | `wagtail_dev` | `wagtail_staging` |
| S3 | `wagtail-media-lesson5` | `wagtail-media-lesson5-dev` | `wagtail-media-lesson5-staging` |
| IRSA role | `eks-cluster-demo-django-media` | `eks-cluster-demo-django-media-dev` | `eks-cluster-demo-django-media-staging` |
| Host | `django-app.dvankevich.pp.ua` | `django-app-dev.dvankevich.pp.ua` | `django-app-staging.dvankevich.pp.ua` |

One ECR. The tag prefix keeps a dev image from landing on prod: the prod updater accepts only bare numbers. `namePattern` in Image Updater is a glob on the full name, so the pattern `django-app` does not touch `django-app-dev`.

`:latest` is pushed only by the `main` branch job. The `dev` and `staging` jobs do not overwrite this tag.

## Chain after a push

```mermaid
flowchart LR
    Git["git push to dev or staging"] --> Jenkins["Jenkins job for this branch"]
    Jenkins --> ECR["ECR: dev-N or staging-N"]
    ECR --> Updater["Image Updater newest-build"]
    Updater --> App["Application: image.tag"]
    App --> Pod["Pod in wagtail-dev or wagtail-staging"]
```

1. The same GitHub webhook sends the push to `https://jenkins.dvankevich.pp.ua/github-webhook/`.
2. The seed in `modules/jenkins/values.yaml` describes three `pipelineJob`s. Each watches its own branch (`*/main`, `*/dev`, `*/staging`).
3. `Django/Jenkinsfile` builds `Django/Dockerfile` with Kaniko. The tag prefix is taken from the branch Jenkins has already checked out: `main` yields the build number and `:latest`; `dev` and `staging` yield `dev-4` or `staging-4`.
4. The matching Image Updater takes the newest allowed tag once a minute and writes `image.tag` on its Application. There is no commit to Git. This is the same `write-back-method: argocd` as for production. Details of the mechanism itself are in [`ARGOCD_IMAGE_UPDATER.md`](./ARGOCD_IMAGE_UPDATER.md).
5. Argo CD syncs the chart `charts/django-app` from `main` and applies the overlay. The pod starts with `migrate` against its own database.

In an ordinary `pipelineJob`, Jenkins Git puts a name with a repository prefix into `GIT_BRANCH`: `origin/main`, `origin/dev`, `origin/staging`. The Jenkinsfile strips `origin/` (also `refs/heads/`, `refs/remotes/`, and `remotes/`) and selects the tag from that name. The seed in `modules/jenkins/values.yaml` does not set `TRACKED_BRANCH` or `IMAGE_TAG_PREFIX`. The EnvInject plugin is not installed, so those variables would not reach the pipeline anyway. The job name must additionally match the branch: `django-wagtail-ci-dev` builds only `dev`.

The tags `dev-1`, `dev-2`, `dev-10` are not semver `X.Y.Z`. Without an explicit strategy, Image Updater sorts them as strings, and after the ninth build `dev-9` looks newer than `dev-10`. That is why `django-app-dev-updater` and `django-app-staging-updater` have `updateStrategy: newest-build`: the image that appeared in ECR last is selected. The same strategy was already on the prod updater.

## Files in the repository

* `Django/Jenkinsfile` — branch check, tag prefix, `:latest` only for `main`.
* `modules/jenkins/values.yaml` — two additional jobs in the seed DSL.
* `charts/django-app/values-dev.yaml` and `values-staging.yaml` — one replica, HPA disabled, `Service` of type `ClusterIP`, its own host, its own database, its own bucket, and its own role ARN. The rest of the variables stay in `values.yaml`; `AWS_STORAGE_BUCKET_NAME` and `AWS_S3_CUSTOM_DOMAIN` are substituted from `media.bucket`.
* `modules/argo-cd/charts/values.yaml` — Applications `django-app-dev` and `django-app-staging` plus two Image Updaters. `createSecrets=false`, automated sync, `CreateNamespace=true`.
* `modules/media-s3` — optional `name_suffix`. An empty suffix leaves the prod role `eks-cluster-demo-django-media`. In `main.tf` the module is called two more times: `media_s3_dev` and `media_s3_staging`. Each role writes only to its own bucket and trusts only `system:serviceaccount:<namespace>:django`.
* `outputs.tf` — `media_s3_dev_bucket_name`, `media_s3_dev_role_arn`, `media_s3_staging_bucket_name`, `media_s3_staging_role_arn`.
* `scripts/cicd.sh status` also shows `wagtail-dev` and `wagtail-staging`.

`topologySpreadConstraints` in the Deployment template were not changed. On a single replica they add nothing.

## What was done in the cluster outside Git

Secrets did not go into the repository.

* Terraform was applied for `module.media_s3_dev`, `module.media_s3_staging`, `module.argo_cd`, and `module.jenkins`. The prod bucket and the prod role were not renamed.
* Databases `wagtail_dev` and `wagtail_staging` were created on RDS `wagtail-db`, owner `wagtail_user`. A separate RDS instance was not brought up. A database shared with production is unsafe: `Django/entrypoint.sh` runs `migrate` on startup.
* Secrets `django-app-dev-secret` in `wagtail-dev` and `django-app-staging-secret` in `wagtail-staging` contain `SECRET_KEY` and `POSTGRES_PASSWORD`. They have `argocd.argoproj.io/sync-options=Prune=false`, as on the prod secret.
* CNAMEs `django-app-dev` and `django-app-staging` point to the same ingress ELB as production. cert-manager issued Let's Encrypt certificates for both names.
* A Service of type `ClusterIP` receives an internal address once. A pod restart, a new image, and an Argo sync do not change it. A new address appears only if the Service is deleted and created again. External traffic goes to the shared ingress-nginx ELB, not to this ClusterIP. A separate AWS LoadBalancer for dev and staging was not created.

## Verification

```bash
kubectl get application -n argocd
kubectl get deploy,hpa,certificate -n wagtail-dev
kubectl get deploy,hpa,certificate -n wagtail-staging
curl -fsS -o /dev/null -w "dev:%{http_code}\n" https://django-app-dev.dvankevich.pp.ua/
curl -fsS -o /dev/null -w "staging:%{http_code}\n" https://django-app-staging.dvankevich.pp.ua/
```

In dev and staging there should be one available replica, no HPA, and a certificate `Ready`. ECR tags are inspected like this: in the response one image can have several tags, so the `imageTags` column should not be printed as an AWS CLI table.

```bash
aws ecr describe-images \
  --repository-name lesson-5-ecr \
  --region eu-central-1 \
  --query 'sort_by(imageDetails,& imagePushedAt)[-8:].[imagePushedAt,join(`,`, imageTags)]' \
  --output text
```

After a push to `dev`, a tag `dev-<number>` appears, and so does the `image.tag` parameter on Application `django-app-dev`. For `staging` the tag looks like `staging-<number>`. A bare numeric tag and `:latest` do not appear from these jobs.

Stop the pods without deleting Ingress, certificates, and secrets:

```bash
./scripts/dev-staging.sh stop
./scripts/dev-staging.sh start
```

The script sets the Helm parameter `replicaCount=0` on the Application, because otherwise Argo CD selfHeal would bring one replica back. It does not touch production. Command details are in [`scripts/README.md`](../scripts/README.md).
