# Spec: bring-up on an empty account in explicit phases

Roadmap task: "Make a full `terraform plan` work on an empty account (EKS data source read before the cluster exists; see PRD open question 6)".

## Goal

On an empty AWS account the infrastructure comes up in explicit phases, and every phase plans without errors. Today a full `terraform plan` fails there: the EKS data sources (`main.tf:38-44`) look up a cluster that does not exist yet, the ClusterIssuer `kubernetes_manifest` needs the cert-manager CRD at plan time, and the ingress-nginx Service data source needs a live cluster.

The phases, in order:

1. **AWS:** the AWS resources, the EKS cluster included.
2. **Cluster add-ons:** the add-ons, including ingress-nginx and its load balancer.
3. **DNS pause:** the author creates the DNS records by hand.
4. **Rest:** certificates, Jenkins, Argo CD, monitoring and everything else.

This answers `PRD.md` open question 6: the manual DNS step becomes an explicit phase, and DNS stays manual (rule 6).

## Done when

1. On an empty account (with the state bucket created beforehand, see Out of scope), each phase's plan finishes without errors. The first phase's plan shows the AWS part; the cluster part appears in the plans of later phases.
2. At the end of the phase that creates the ingress-nginx load balancer, the terminal shows, in English:
   - the load balancer hostname the records must point to;
   - a list of CNAME records: every name in `app_hosts` except `prometheus`, each with its target;
   - the command to check each name (`dig +short <host>`) and the expected result;
   - the command that starts the next phase.
3. Before the phase after the DNS pause starts, it checks that every name in that list resolves to the load balancer, through a CNAME or A records. If any name does not, the phase does not start and lists each failing name with what it resolves to now, and suggests retrying later because DNS may not have propagated.
4. An explicit flag skips the DNS check (for example, to check through port-forward without DNS).
5. Any phase can be run again safely: a rerun creates what is missing and leaves what exists intact.
6. A phase run before the phase it depends on has finished does not start and says, in English, which phase to run first.
7. A phase that runs `apply` first checks the cluster pause state. If the cluster is paused, the phase does not start and says, in English, to run `scripts/cluster-pause.sh resume` first.
8. On an infrastructure that is already deployed, plain `terraform plan` and `terraform apply` without `-target` work as today: one command shows and applies the changes to AWS and the cluster together, with no DNS check blocking them.
9. On such an infrastructure, plain `terraform apply` warns, without failing, when a name in the list does not resolve to the load balancer.
10. `terraform validate` and `terraform fmt -check -recursive` pass.
11. `docs/DEPLOYMENT.md` and `docs/uk/DEPLOYMENT.md` describe the phases, the DNS pause and the manual state-bucket step before `terraform init`. The targeted-apply note for the cert-manager CRD is replaced by the phases. `README.md`/`README.uk.md` and `scripts/README.md` are updated wherever they describe bring-up or the new phase commands.
12. `PRD.md` moves open question 6 into the business rules with the answer above.

## Edge cases

- **A phase fails halfway.** The author fixes the cause and runs the same phase again. Nothing is rolled back automatically.
- **Phases out of order.** Running a later phase first (for example, the post-DNS phase while there is no cluster) is refused with the name of the phase to run first, not a Terraform error.
- **DNS not propagated yet.** The post-DNS phase refuses and lists the failing names; the author retries later or uses the skip flag.
- **A records instead of CNAME.** `docs/DEPLOYMENT.md` allows both; the check accepts a name whose addresses are the load balancer's.
- **`prometheus`.** It has no public record, so it is neither listed nor checked.
- **Cluster paused.** No pause is possible on an empty account, but phases can be rerun on a deployed infrastructure; there, a paused cluster blocks any phase that runs `apply`, so a phase never undoes a pause.
- **Day-to-day changes.** Phases are for a fresh bring-up. Routine changes keep using plain `terraform plan`/`apply`, which only warns about DNS.

## Out of scope

- Creating the S3 state bucket on an empty account: it stays a manual step before `terraform init`, only documented. `module.s3_backend` and `backend.tf` are unchanged.
- Automating DNS records (Route53 or the registrar's API).
- `terraform destroy` and teardown order.
- `PRD.md` open question 2: plain `terraform apply` does not detect a cluster pause.
- Changes to Jenkins, Argo CD, the app Helm chart and CI scripts beyond what the phases strictly need.
- Running `terraform plan`/`apply` against AWS: the author runs the empty-account bring-up. Checks on the implementer's side are `terraform validate`, `terraform fmt -check -recursive` and checks of the phase scripts that make no AWS calls.
