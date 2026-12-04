# PA-1 — Separate and limit highly privileged/administrative users

**Project:** ForgeTask — Security Engineering (Yellow Team), Fontys AV-CSP  
**Benchmark:** Microsoft Cloud Security Benchmark v2 (preview)  
**Related BoK risk:** R-04 — privileged access (verify against the original risk matrix)  
**Status:** Baseline documented; target design proposed; implementation and validation pending  
**Branch:** `security/pa-1` (proposed)  
**Actual time spent:** Pending. Initial planning estimate: 4 hours.

## 1. Problem

After implementing NS-2, NS-1 and NS-6, I reviewed who can change the security configuration of my Azure environment. I found that the same GitHub Actions service principal is used by Terraform, the application deployment and the AKS power workflow. It has Contributor and User Access Administrator at subscription scope, as well as Storage Blob Data Contributor at the Terraform state storage account.

This means that federated authentication alone does not provide least privilege. If the automation identity is compromised, its resource management and access-management permissions can affect ForgeTask and unrelated resources in my subscription. My objective is to reduce this blast radius, separate routine deployment from infrastructure administration, and retain an authorized administrative recovery path.

## 2. Decision

| Alternative | Trade-off | Decision |
|---|---|---|
| Keep one subscription-level automation identity | Simple, but combines resource and access administration | Rejected |
| Scope the existing identity to the project only | Reduces the subscription-wide blast radius, but deployment and infrastructure remain combined | Fallback if separate identities are blocked |
| Two user-assigned managed identities with GitHub OIDC | Separate routine responsibilities without persistent client secrets or new app registrations; requires federation and workflow changes | Selected, subject to permissions and testing |
| Delegate conditional RBAC administration to the infrastructure pipeline | More automated IAM changes but introduces condition design and additional privileges | Deferred; use authorized human approval and local application for IAM changes |
| Entra-integrated AKS, PIM and dedicated administrator accounts | Better individual authentication and privileged access governance; depends on institutional tenant permissions and licensing | Deferred pending Fontys approval |

I selected resource-scoped Azure RBAC and separate user-assigned managed identities (UAMIs). Azure Resource Manager creates the managed identity in the subscription's existing tenant; I do not need to connect a second directory. I intend to keep the automation identities outside the application resource group, so the infrastructure identity's Contributor assignment does not directly allow it to modify their federation settings. The existing Owner account remains the authorized administrative path. This is a scope reduction, not a claim that the infrastructure identity is unprivileged.

## 3. MCSB v2 mapping

| Control | Selected implementation | Status |
|---|---|---|
| PA-1.1 — Restrict and limit highly privileged/administrative users in Microsoft Entra | Document institutional tenant restrictions; no tenant role changes | Restricted / not validated |
| PA-1.2 — Restrict and limit highly privileged/administrative users at Azure resource level | Replace broad automation privileges with scoped roles; reserve role assignment management for the authorized administrator | Pending |
| PA-7 — Follow just enough administration | Separate infrastructure and deployment responsibilities; review effective permissions | Supporting control, pending |
| IM-3 — Managed identities | Preserve existing workload federation and use OIDC for automation | Existing workload identity; new automation identities pending |

## 4. Target design

```mermaid
flowchart LR
  H[Authorized subscription Owner] -->|IAM changes / recovery| S[Azure subscription]
  P[Pull request] -->|fmt / init without backend / validate| V[Static checks]
  G[Trusted main branch] --> I[Infrastructure environment OIDC]
  G --> D[Application environment OIDC]
  I --> U[Infrastructure UAMI]
  D --> A[Deployment UAMI]
  U -->|Contributor| R[ForgeTask resource group]
  U -->|Blob Data Contributor| T[Terraform state container]
  A -->|Reader| R
  A -->|AcrPush| C[ACR]
  A -->|Cluster User credential| K[AKS]
  K -->|Existing CSI workload identity| KV[Key Vault]
```

| Identity | Proposed role and scope | Purpose / limitation |
|---|---|---|
| Human administrator | Existing subscription Owner | IAM changes and recovery; standing privilege remains |
| Infrastructure UAMI | Contributor at `rg-forgetask-baseline` | Manage existing project infrastructure; no routine Azure role assignment writes |
| Infrastructure UAMI | Storage Blob Data Contributor at `tfstate` container | Read/write/lock existing remote state; state remains sensitive |
| Deployment UAMI | Reader at project RG | Discover existing ACR, AKS, database and public hostname |
| Deployment UAMI | AcrPush at the registry (verify registry permission mode) | Push and pull images |
| Deployment UAMI | Azure Kubernetes Service Cluster User Role at AKS | Retrieve kubeconfig; on non-Entra AKS this is effectively cluster-admin |
| Power workflow | Infrastructure UAMI (same trusted infrastructure environment) | AKS start/stop/status; separate custom power role deferred |
| AKS cluster, kubelet, AGIC, CSI and workload identities | Preserve existing assignments | Avoid disrupting NS-1/NS-2/NS-6 and secret retrieval |
| Old shared automation SP | Remove its three verified Azure assignments after cutover | Retire broad access; revoke old federation if authorized |

The infrastructure identity can still change security resources and access AKS indirectly. The deployment identity can still administer Kubernetes through local credentials. The separation is meaningful at Azure resource level but is not full separation inside the cluster.

## 5. Validation plan

| ID | Test | Expected outcome | Actual / evidence |
|---|---|---|---|
| PA1-T01 | Baseline role inventory | Shared SP has subscription Contributor and User Access Administrator | Observed in CLI inventory; insert sanitized evidence |
| PA1-T02 | Create identities and inspect federation / scoped assignments | Two distinct principal IDs, trust limited to intended environments | Pending |
| PA1-T03 | Infrastructure workflow | Remote state init, validation and plan work; routine apply only if reviewed and no IAM changes | Pending |
| PA1-T04 | Deployment workflow | OIDC, ACR push, AKS rollout, HTTPS route and existing CSI work | Pending |
| PA1-T05 | Negative test using deployment identity | No access to Terraform state container or unrelated PoC RG; no IAM write permission | Pending |
| PA1-T06 | Revoke legacy roles and repeat scoped inventory | No old subscription-level assignments or legacy state assignment | Pending |
| PA1-T07 | Pull request checks and OIDC boundary | PR runs static checks only, no Azure login/state access; environments restrict deployment to main | Pending |
| PA1-T08 | Regression and administrative recovery | Human Owner retained; AKS power status and existing NS controls remain functional | Pending |

## 6. Implementation and evidence

### 6.1 AS-IS analysis

I used Azure CLI to list role assignments at subscription and resource-group scope, including inherited assignments. I also inspected managed identities and the AKS authentication configuration. I used aliases rather than publishing user, tenant or principal identifiers.

| Principal | Observed roles / scope |
|---|---|
| Human administrator | Owner at subscription; multiple vault data-plane roles; state storage data contributor |
| Shared GitHub SP | Contributor and User Access Administrator at subscription; Storage Blob Data Contributor at state storage account |
| AKS cluster identity | Contributor at AKS managed node RG |
| Kubelet | AcrPull at ACR |
| Application workload identity | Key Vault Secrets User at ForgeTask vault |
| AGIC | Reader at project RG; Contributor at gateway; Network Contributor at node RG and gateway subnet |
| CSI add-on identity | No explicit assignment in the supplied inventory |

AKS reports `enableRbac=true`, no Entra-managed or Azure RBAC integration in the query, and local accounts enabled. The existing workflow obtains cluster credentials using `az aks get-credentials`. Microsoft documents that the cluster user credential has the same effect as the admin credential for a non-Entra cluster. I will not disable local accounts without an independently tested replacement authentication path.

Evidence: [insert role assignment and AKS configuration screenshots; redact identifiers consistently].

### 6.2 Identity separation and OIDC

My proposed implementation uses two UAMIs in a separate identity resource group, created by the authorized administrator. Each identity trusts the intended GitHub environment, with deployment branch rules restricting it to main. I will verify the exact OIDC subject format used by my repository (including immutable owner/repository IDs if applicable). GitHub environment protection and branch protection are complementary; neither should be assumed until configured and tested.

Evidence: [insert identity and federated credential metadata, without raw tokens].

### 6.3 RBAC and remote state

The project resource group will receive the infrastructure Contributor assignment, while the Terraform state role will be scoped to its blob container. The deployment identity will receive the discovery and deployment roles only. I will retain the existing Terraform-managed application role assignments; future changes to those assignments require an administrator-run reviewed plan/apply rather than granting the automation identity unrestricted access administration. The infrastructure role cannot independently recreate the project resource group after deletion; bootstrap/recovery is an administrator operation.

Evidence: [insert scope and role inventory before/after].

### 6.4 Workflow migration and legacy access removal

The pull-request job will validate Terraform without initializing the remote backend. Trusted main workflows will use environment-scoped client IDs and the corresponding federated credentials. I will remove the old bootstrap instructions that create subscription-wide automation roles, and avoid rerunning the original bootstrap. After the new workflows pass, I will remove only the three old role assignments that I verified, and revoke old federation if permitted. I will preserve my human Owner account throughout the transition.

Evidence: [insert successful workflow and final role inventory].

## 7. Security testing

### PA1-T01/T02 — Inventory and identity verification

![IDENTITY VERIFICATION](image-43.png)

Actual results: baseline observed; new identities pending. Record role names, scopes, principal aliases and federated subjects. Do not publish raw tokens or state.

### PA1-T03/T04 — Positive controls

Run infrastructure plan and application deployment under the respective OIDC identities. Verify Terraform uses the original state, the application rollout succeeds, and the HTTPS endpoint is functional. Verify the gateway and private data paths remain configured. A no-change plan proves read/refresh capability, not all future write operations.

**When setting up OIDC federation between GitHub Actions and Azure (Workload Identity Federation), the workflow failed with error AADSTS700213 because the subject registered in the Managed Identity was truncated (nvironment:infrastructure) and did not match the actual token claim sent by GitHub (repo:varfmx21@149252199/azure-iac@1435885643:environment:infrastructure). This happened because running $SUBJ_BASE:environment:infrastructure without curly braces caused the shell (Zsh) to interpret :e as a file-extension expansion modifier, stripping out the variable's value. It was resolved by updating the federated credentials via Azure CLI while explicitly delimiting the variable with braces (${SUBJ_BASE}:environment:...).



![cicd pipeline plan no changes](image-44.png)
but this not ensure that have minnimun privilieged

![ci cd images creation and deploy working eith new permissions boundaries](image-45.png)

![login succesfully normal](image-46.png)


### PA1-T05 — Negative controls

Run the negative checks as the deployment identity in its own trusted GitHub job, not from my local Owner session. Test read access to an existing unrelated resource group and the state container using Azure AD authentication. Expect explicit authorization failures rather than DNS errors or missing resources. Query effective ARM permissions and check that role assignment writes are not granted; do not create an actual privileged role assignment merely to test denial. Record any unexpected allowed access as a failure and investigate.

      - name: PA-1 negative access tests
        run: |
          echo "Test 1: Access to unrelated resource group"

          if az group show \
            -n rg-poc-security \
            --query name -o tsv; then
            echo "FAIL: Unexpected access"
            exit 1
          else
            echo "Inspect error to confirm authorization denial"
          fi

          echo "Test 2: Access to Terraform State"

          if az storage blob list \
            --account-name sttfstate85923269 \
            --container-name tfstate \
            --auth-mode login \
            --num-results 1 \
            --query "length(@)" \
            -o tsv; then
            echo "FAIL: Unexpected state access"
            exit 1
          else
            echo "Inspect error to confirm authorization denial"
          fi


![error expected](image-47.png)
this came up with the errors expected that they dont have acces outside this scope.


### PA1-T06/T07 — Legacy access and untrusted code

Inspect the old service principal's remaining role assignments, confirm no active workflow uses its client ID, and verify that pull requests use no Azure credentials or remote state. Record the branch restrictions of both GitHub environments.

![permission of owner and admin (me)](image-49.png)

then i run this same command inside the cicd to show the permissions

![cicd output](image-50.png)

we can see the audit to the id-forgetask-gha-deploy, only this resource group have the read access.

## delete

![show asignations before](image-51.png)
Role                           Scope                                                                                                                                                  AssignmentID
-----------------------------  -----------------------------------------------------------------------------------------------------------------------------------------------------  --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
Contributor                    /subscriptions/50f61f7d-a424-49e8-90f6-2c2c6c79c985                                                                                                    /subscriptions/50f61f7d-a424-49e8-90f6-2c2c6c79c985/providers/Microsoft.Authorization/roleAssignments/fba4c10c-8325-4666-8318-b08192f4efda
User Access Administrator      /subscriptions/50f61f7d-a424-49e8-90f6-2c2c6c79c985                                                                                                    /subscriptions/50f61f7d-a424-49e8-90f6-2c2c6c79c985/providers/Microsoft.Authorization/roleAssignments/5177f080-0d85-4583-b962-358d5793ff01
Storage Blob Data Contributor  /subscriptions/50f61f7d-a424-49e8-90f6-2c2c6c79c985/resourceGroups/rg-forgetask-tfstate/providers/Microsoft.Storage/storageAccounts/sttfstate85923269  /subscriptions/50f61f7d-a424-49e8-90f6-2c2c6c79c985/resourceGroups/rg-forgetask-tfstate/providers/Microsoft.Storage/storageAccounts/sttfstate85923269/providers/Microsoft.Authorization/roleAssignments/5e04cb5a-243a-48a5-b804-efc83d20316a



## 8. Validation summary

| Test | Result | Evidence |
|---|---|---|
| PA1-T01 | Baseline recorded | CLI inventory supplied |
| PA1-T02–T08 | Pending | Add actual results and figures after implementation |

## 9. Residual risks and operational considerations

- My human account retains standing subscription Owner permissions. Tenant-level privileged roles, MFA policy and PIM remain outside the verified scope due to Fontys restrictions.
- Contributor at the application RG is still powerful: the infrastructure identity can modify security controls, workloads and application-managed identities. This is not a custom least-privilege role.
- Without Entra integration, the deployment identity retrieves a local kubeconfig with administrative capabilities. Namespace-level restrictions are not claimed. A compromised deployment can also affect application data or secrets indirectly.
- The infrastructure identity can read and modify sensitive state; it must remain isolated from untrusted PRs. State storage account shared-key configuration and additional state protection require separate review.
- GitHub environments restrict branch access but do not inherently bind tokens to a single workflow file. Repository administrators and trusted main-branch code remain part of the trust boundary.
- Managed AKS and AGIC permissions are retained; they should be reviewed again if the architecture changes. Existing NS-1/NS-2/NS-6 residual risks remain.
- Removing roles or federation can disrupt automation. I will use a staged migration, verify replacement access, and retain authorized recovery. Changes to access are logged and should be monitored later.
- If separate UAMIs are blocked by subscription policy, I will record the error and use a scoped existing identity as a fallback; I will not claim separation that was not achieved.

## 10. Learning reflection and implementation time

**LO3 — Security Specialist:** I will explain the differences between client ID and principal ID, authentication and authorization, Entra roles and Azure resource roles, inherited scopes, OIDC trust and Kubernetes authorization. I will demonstrate both allowed operations and explicit denials using the correct identity.

**LO4 — Professional standard:** I will justify my selection using the risk identified in the baseline, compare alternatives, record the institutional constraints and verify the migration without unnecessary disruption. I will explain why administrative recovery is preserved and why the remaining local AKS access and standing Owner are residual risks.

Actual time spent: **Pending** (record real time after the work). The previous NS controls total 17 hours as reported; PA-1 time is not yet counted.

## 11. Official references

- Microsoft Cloud Security Benchmark v2 — PA-1: https://learn.microsoft.com/en-us/security/benchmark/azure/mcsb-v2-privileged-access#pa-1-separate-and-limit-highly-privilegedadministrative-users
- Microsoft — Azure RBAC best practices: https://learn.microsoft.com/en-us/azure/role-based-access-control/best-practices
- Microsoft — GitHub Actions OIDC: https://learn.microsoft.com/en-us/azure/developer/github/connect-from-azure-openid-connect
- Microsoft — Federated identity credentials on UAMI: https://learn.microsoft.com/en-us/entra/workload-id/workload-identity-federation-create-trust-user-assigned-managed-identity
- Microsoft — AKS kubeconfig access: https://learn.microsoft.com/en-us/azure/aks/control-kubeconfig-access
- Microsoft — Assign roles using CLI: https://learn.microsoft.com/en-us/azure/role-based-access-control/role-assignments-cli
- HashiCorp — AzureRM backend: https://developer.hashicorp.com/terraform/language/backend/azurerm
- GitHub — OIDC reference: https://docs.github.com/en/actions/reference/security/oidc
- Repository: https://github.com/varfmx21/azure-iac
