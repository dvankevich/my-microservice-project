# PRD: my-microservice-project

## What it is and for whom

A teaching DevOps project. It shows how to build, secure, deploy and operate a containerised web app on AWS EKS with Terraform, Helm, Jenkins and Argo CD (GitOps). The deployed app is a stub Wagtail CMS site; it stays a stub on purpose, as the workload the infrastructure demonstrates.

The user is the project author, who builds and runs it alone while learning. Prod holds no real data.

## Main functions

- **Infrastructure as code:** one Terraform stack creates the VPC, EKS (general and prod node groups), ECR, RDS PostgreSQL, S3 media buckets, IRSA roles, cluster add-ons (ingress-nginx, cert-manager, metrics-server, cluster-autoscaler), Jenkins, Argo CD with Image Updater, Prometheus and Grafana.
- **Three environments on one cluster:** prod (`wagtail`), dev (`wagtail-dev`) and staging (`wagtail-staging`), each with its own host, database, media bucket and image tag stream.
- **CI with security gates:** Jenkins runs SAST (Bandit, Semgrep), secret and IaC scans (Gitleaks, Trivy), unit tests, a Kaniko build to ECR, an image scan and a DAST scan (OWASP ZAP), then publishes a merged security report.
- **GitOps CD:** Argo CD Image Updater picks the newest matching tag and Argo CD syncs the Helm chart.
- **Operations:** pause and resume the whole cluster to save money, start and stop CI/CD, start and stop dev and staging, plus live-cluster tests for TLS, self-healing, zero-downtime rollout and HPA under load.
- **App:** Wagtail admin, page serving, search, document and image uploads to S3, and `healthz`/`readyz` probes.

## Business rules

Confirmed by the author:

1. Cost beats resilience. One shared RDS instance (single-AZ, 1-day backups, no final snapshot) and one NAT gateway serve all three environments, and that is acceptable.
2. Prod data may be lost; there is none.
3. Hard-coded AWS account ID, region, role ARNs and hostnames are an accepted simplification, not bugs.
4. The author may push straight to `main`. There is no review gate and no promotion approval.
5. The cluster is paused (`scripts/cluster-pause.sh`) whenever the author is not working with dev or staging.
6. DNS records are managed by hand at the domain registrar. Infrastructure bring-up must include a pause after the ingress load balancer exists, so the author can point the CNAMEs at it before certificates are issued and hosts are checked. On an empty account the pause is an explicit phase of `scripts/bring-up.sh` (`aws`, `addons`, DNS, `rest`): it prints the records to create, and the next phase starts only when every public host resolves to the load balancer, unless the author skips the check with a flag. On a deployed stack, plain `terraform plan`/`apply` only warn about such hosts.
7. No tool is mandatory; any part of the stack may be replaced.

Taken from the code (see the evidence list at the end):

8. Only `main`, `dev` and `staging` build. Each Jenkins job builds only its own branch.
9. Image tags: `<build>` for prod (also `latest`), `dev-<build>` and `staging-<build>`. Each environment deploys only its own tag pattern, newest build first.
10. `[skip ci]` in a commit subject skips webhook builds, while manual builds ignore it. Full scans run on every branch except `dev`, where `[with scans]` turns them on.
11. DAST runs on staging always, on dev only with full scans, and never on main. It runs only after the target reports the new version on `/readyz/`. ZAP warnings do not fail the build.
12. IaC scan fails the build on CRITICAL findings only; HIGH is reported. The image scan fails only on fixable CRITICAL.
13. All environments deploy the Helm chart from `main`.
14. Prod runs 2 to 6 replicas under CPU autoscaling (70%) on dedicated production nodes. Dev and staging run 1 replica with no autoscaling.
15. Each environment answers only on its own host (`ALLOWED_HOSTS`), built from one domain plus per-service prefixes.
16. Document uploads: only csv, docx, key, odt, pdf, pptx, rtf, txt, xlsx and zip, up to 10 MB each.
17. Readiness means the database answers. When it does not, `readyz` returns 503 and the pod gets no traffic.
18. Media files in S3 are publicly readable. **Probably a mistake; may need fixing** (author's answer). Today the buckets have a public-read policy, and Trivy ignores that finding on purpose.

## Open questions

1. Is there a monthly AWS budget, and what is the amount? It decides how far the cost-over-resilience rule goes.
2. Is "never run `terraform apply` while the cluster is paused" a hard rule, or should apply detect the pause?
3. What must stay unchanged: the module layout, Jenkins, Argo CD? "No tool is mandatory" leaves the structure open.
4. Is the project assessed by anyone else (an instructor or reviewer)? If so, what do they check?
5. Media buckets: should they become private (signed URLs or CloudFront), and must images stay public while documents become private?

## Rules taken from code: evidence

| Rule | Source |
|---|---|
| 8. Allowed branches | `Django/Jenkinsfile:31-38` |
| 8. Job builds its own branch | `Django/Jenkinsfile:40-50` |
| 9. Tag format and `latest` | `Django/Jenkinsfile:67-69` |
| 9. Tag pattern per environment, newest build | `modules/argo-cd/charts/values.yaml:96-97, 112-113, 128-129` |
| 10. `[skip ci]`, manual builds | `Django/Jenkinsfile:52-59` |
| 10. `[with scans]`, full scans | `Django/Jenkinsfile:64-65` |
| 11. DAST branches | `Django/Jenkinsfile:152-155` |
| 11. Wait for new version on `/readyz/` | `scripts/ci/dast.sh:7-20` |
| 11. ZAP warnings do not fail (`-I`) | `scripts/ci/dast.sh:55-61` |
| 12. IaC CRITICAL fails, HIGH reported | `scripts/ci/sec-scan.sh:47, 57-58` |
| 12. Image scan | `scripts/ci/image-scan.sh:17-20, 27-31` |
| 13. Chart from `main` | `modules/argo-cd/charts/values.yaml:7, 36, 66` |
| 14. Prod replicas and HPA | `charts/django-app/values.yaml:1, 32-36` |
| 14. Prod node group and taint | `modules/eks/node.tf:105-141` |
| 14. Dev: 1 replica, no HPA | `charts/django-app/values-dev.yaml:1, 12-13` |
| 15. Host per environment | `modules/argo-cd/charts/values.yaml:16-21` |
| 15. Hosts from one domain | `main.tf:60-71` |
| 16. Upload extensions and size | `Django/mysite/settings/base.py:182, 185` |
| 17. Readiness checks DB | `Django/mysite/health.py:16-26` |
| 18. Public-read media | `modules/media-s3/s3.tf:40-67` |
| 1. Shared single-AZ RDS, 1-day backups, no final snapshot | `main.tf:228-238` |
