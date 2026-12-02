# NS-2 — Secure cloud native services with network controls

**Project:** ForgeTask — Azure Secure Application  
**Date:** 30 November 2026  
**Related risk:** R-03 — Cloud misconfiguration and exposed services  
**Implementation time:** 6 hours (3 hours PostgreSQL + 3 hours Key Vault)  
**Status:** Implemented for PostgreSQL and Key Vault

## 1. Problem and security objective

In my initial Azure environment, the AKS workload was using Azure Database for PostgreSQL Flexible Server and Azure Key Vault through their public endpoints. PostgreSQL had a firewall rule called `allow-azure-services`, with the start and end IP set to `0.0.0.0`. This allowed connection attempts from Azure services outside my subscription, although database authentication was still required. Key Vault also had public network access enabled, while access to its secrets was controlled through Azure RBAC.

Based on R-03 in my BoK, I wanted to reduce the exposure of both services without changing the existing application logic or replacing the resources. My objective was to keep the backend functional while moving its access to PostgreSQL and Key Vault onto private network paths and disabling public data-plane access.

I am using Azure for Students in the Fontys tenant, where I have limitations on Microsoft Entra ID administration. This implementation uses the existing Azure resources and workload identity, so I did not need to change directories or create a new Entra ID application.

## 2. Research and design decision

Before implementing the control, I compared the following networking alternatives:

| Alternative | Advantages and limitations | Decision |
|---|---|---|
| Public access with IP firewall | Simple, but relies on trusted public egress IPs and retains a public endpoint. | Fallback only if private connectivity is unavailable. |
| Service endpoints | Can restrict supported services to selected subnets over the Azure backbone, but use the service's public endpoint rather than a dedicated private IP. | Not selected for this iteration. |
| Private Link + Private DNS | Provides a private IP for a specific service, preserves the existing hostname and allows public access to be disabled. Adds recurring costs. | Selected for PostgreSQL and Key Vault. |
| PostgreSQL VNet integration | Uses a delegated subnet. Changing the networking model of my existing public-mode server would require a migration or redevelopment approach. | Not selected to avoid unnecessary migration risk. |

I selected Private Link because I could keep my existing PaaS resources and add private connectivity to them. I also decided to deploy both private endpoints in one dedicated subnet, rather than creating a separate subnet for each service. This keeps the architecture simple and limits additional infrastructure within the student budget.

## 3. MCSB v2 mapping

| Subcontrol | Implementation in my environment | Status |
|---|---|---|
| NS-2.1 — Use Private Link for service connection | Private endpoints, linked Private DNS zones and public access disabled for PostgreSQL and Key Vault. | Implemented for both services |
| NS-2.2 — Deploy service into VNet | Existing AKS VNet integration and a dedicated subnet for private endpoint interfaces. | Partial: subnet traffic restrictions and NSGs remain to be implemented with NS-1. The PaaS resources themselves are not deployed into this subnet. |
| NS-2.3 — Configure service native firewall | Removed the broad PostgreSQL firewall rule; disabled public access on both services; configured Key Vault default deny and no trusted-services bypass. | Implemented in Terraform; PostgreSQL external rejection still needs separate evidence. |
| NS-2.4 — Use Network Security Perimeter | Additional PaaS perimeter isolation. | Deferred due to project scope, complexity and budget. |

This mapping describes the selected application scope, not full compliance with the benchmark. ACR private connectivity is deferred because it would require Premium and a deployment runner with private network access. The AKS API server remains a separate access-management and deployment-networking concern.

## 4. Target architecture

![NS-2 architecture for ForgeTask](ns-2-arq.png)

*Figure 1 — Target design for private connectivity to PostgreSQL and Key Vault.*

The existing VNet and PostgreSQL server are located in Denmark East. AKS uses the existing `snet-flat` subnet (`10.10.1.0/24`). I added `snet-private-endpoints` (`10.10.2.0/27`) inside the same VNet (`10.10.0.0/16`).

The private endpoints are network interfaces with private IP addresses in the new subnet. They provide access to the PaaS services, but the services themselves are managed by Azure outside the VNet. The Private DNS zones are linked to the VNet, so the workloads can continue using their original service hostnames. The frontend and backend are separate Kubernetes Deployments. The subnet boundaries alone do not enforce traffic isolation.

## 5. AS-IS analysis and baseline testing

Before making changes, I used Azure CLI and a temporary BusyBox diagnostic pod (`ns2-diagnostics`) in the `forgetask` namespace to test the original DNS resolution and TCP connectivity.

### 5.1 DNS resolution

```bash
kubectl exec -n forgetask ns2-diagnostics -- nslookup "$DB_HOST"
kubectl exec -n forgetask ns2-diagnostics -- nslookup "$KV_HOST"
```

| Target | Observed result |
|---|---|
| PostgreSQL | `9.205.31.118` (public IP) |
| Key Vault | `9.205.50.143`, `9.205.39.24`, `9.205.50.142` (public IPs) |

Both hostnames could be resolved through the AKS DNS server (`10.20.0.10`). No custom DNS servers were configured in the VNet. The PostgreSQL hostname already returned a `privatelink` CNAME, but the final IP was public. I learned that a Private Link CNAME alone is not evidence that private connectivity is in use.

### 5.2 TCP connectivity

```bash
kubectl exec -n forgetask ns2-diagnostics -- nc -zv -w 5 "$DB_HOST" 5432
kubectl exec -n forgetask ns2-diagnostics -- nc -zv -w 5 "$KV_HOST" 443
```

| Target | Observed result |
|---|---|
| PostgreSQL TCP 5432 | Connection timed out |
| Key Vault TCP 443 | Connection open |

During troubleshooting I realized that I had not started the PostgreSQL server before the initial test. Therefore, I cannot use the original timeout as evidence that the public route was blocked by a network security control. This taught me to verify the resource's operational state before diagnosing DNS or firewall issues.

## 6. PostgreSQL private connectivity

### 6.1 Terraform implementation

I connected my local Terraform environment to the existing remote state in Azure Storage. This allowed me to manage the same resources as GitHub Actions without creating another Terraform state.

In [`terraform/network-security.tf`](../terraform/network-security.tf), I declared four resources:

| Resource | Purpose |
|---|---|
| `azurerm_subnet.private_endpoints` | Dedicated endpoint subnet, `10.10.2.0/27`. |
| `azurerm_private_dns_zone.postgres` | Private DNS zone `privatelink.postgres.database.azure.com`. |
| `azurerm_private_dns_zone_virtual_network_link.postgres` | Makes the zone available in the ForgeTask VNet. |
| `azurerm_private_endpoint.postgres` | Connects the subnet to the existing PostgreSQL server through subresource `postgresqlServer`. |

I used the Azure-recommended zone name and disabled DNS auto-registration because this zone is intended for service endpoint records, not VM hostname registration. The DNS zone group manages the associated endpoint record.

After reviewing the Terraform plan, I applied the changes locally.

![Terraform apply for the four PostgreSQL networking resources](image.png)

*Figure 2 — Deployment of the subnet, Private DNS zone, VNet link and PostgreSQL private endpoint.*

### 6.2 Private Endpoint and DNS validation

![PostgreSQL endpoint status and DNS record](image-1.png)

*Figure 3 — Private endpoint provisioned successfully, connection Approved, and DNS record pointing to 10.10.2.4.*

I repeated the original DNS test from the diagnostic pod without changing the PostgreSQL hostname.

![PostgreSQL private DNS resolution from AKS](image-2.png)

*Figure 4 — The original hostname now resolves to 10.10.2.4 instead of 9.205.31.118.*

The new IP belongs to the dedicated private endpoint subnet. This confirms that workloads inside the VNet are resolving the database to the private endpoint.

### 6.3 TCP connectivity retest

![PostgreSQL TCP connection to the private IP](image-3.png)

*Figure 5 — TCP port 5432 is open at 10.10.2.4 from the AKS diagnostic pod.*

The test demonstrates that the private route is reachable. TCP connectivity does not by itself verify the database credentials, authorization or certificate validation.

### 6.4 Removing public access

Once private connectivity was working, I removed the broad firewall rule from [`terraform/postgres.tf`](../terraform/postgres.tf).

![Original allow-azure-services firewall rule](image-4.png)

*Figure 6 — The original public firewall rule that was removed from Terraform.*

![Terraform apply destroying the PostgreSQL firewall rule](image-5.png)

*Figure 7 — Terraform confirms the firewall rule was destroyed.*

I then changed the existing server configuration to:

```hcl
public_network_access_enabled = false
```

I separated these changes to preserve service availability while validating the private path and removing the public rule before disabling public network access. The server was not replaced. The final Terraform configuration declares public access disabled; a separate live configuration output and external PostgreSQL connection rejection should be captured to complete the negative test.

**Actual implementation time: 3 hours.**

## 7. Key Vault private connectivity

### 7.1 Defense in depth and reuse of the BoK PoC

![Key Vault security layers](image-6.png)

*Figure 8 — Network connectivity, Workload Identity and RBAC as complementary security layers.*

For Key Vault I wanted to preserve the Workload Identity and Secrets Store CSI Driver that I implemented during my BoK. The backend uses the Kubernetes service account `forgetask-sa` and its federated identity to authenticate, and the `Key Vault Secrets User` role authorizes secret access.

By implementing NS-2, an identity with permission to access secrets also needs a permitted network path to the vault data plane. Likewise, a workload with private network connectivity still needs the required authentication and authorization. Private Link does not replace these existing controls.

### 7.2 Terraform implementation

I reused the private endpoint subnet created for PostgreSQL and added three more resources in `network-security.tf`:

| Resource | Purpose |
|---|---|
| `azurerm_private_dns_zone.keyvault` | DNS zone `privatelink.vaultcore.azure.net`. |
| `azurerm_private_dns_zone_virtual_network_link.keyvault` | Links the zone to the ForgeTask VNet. |
| `azurerm_private_endpoint.keyvault` | Creates private connectivity to the existing vault through subresource `vault`. |

![Terraform resources for Key Vault private connectivity](image-7.png)

*Figure 9 — Creation of the three Key Vault networking resources.*

I did not need to change the existing workload identity, service account or original Key Vault hostname. This made the second implementation simpler because it reused the same design as PostgreSQL.

### 7.3 Private Endpoint and DNS validation

![Approved Key Vault private endpoint](image-8.png)

*Figure 10 — Key Vault private endpoint provisioning succeeded and the connection is Approved.*

![Key Vault private DNS resolution from AKS](image-9.png)

*Figure 11 — The original Key Vault hostname resolves to 10.10.2.5 inside the endpoint subnet.*

Before the implementation, the hostname resolved to public IP addresses such as `9.205.50.142`. After the changes, it resolves to `10.10.2.5` from AKS.

### 7.4 TCP connectivity and CSI integration

![Key Vault TCP 443 connectivity through the private IP](image-10.png)

*Figure 12 — TCP port 443 is reachable at 10.10.2.5 from the diagnostic pod.*

I also checked the SecretProviderClass and SecretProviderClassPodStatus to see whether the backend's CSI secret mount was still available.

![CSI mount status for the backend](image-11.png)

*Figure 13 — The existing backend pod reports Mounted: true.*

This confirms the existing mount status. It does not by itself prove that a new pod retrieved secrets after the public network access was disabled. A fresh rollout and a new mount status should be captured separately.

### 7.5 Removing public access and negative testing

Before restricting the vault, I ran the following command from my local terminal using my existing authorized identity:

```bash
az keyvault secret list --vault-name "$KV" --query 'length(@)' -o tsv
```

![Four Key Vault secret objects listed before lockdown](image-12.png)

*Figure 14 — The external CLI could list four secret objects before the network restriction, without displaying their values.*

I then added the following settings to the existing `azurerm_key_vault.kv` resource in [`terraform/main.tf`](../terraform/main.tf):

```hcl
public_network_access_enabled = false

network_acls {
  default_action = "Deny"
  bypass         = "None"
}
```

![Key Vault network lockdown declared in Terraform](image-13.png)

*Figure 15 — Public access disabled, default deny and no trusted-services bypass.*

I repeated the same CLI operation after applying the restriction.

![Key Vault external connection rejected](image-14.png)

*Figure 16 — The data-plane request is denied with `ForbiddenByConnection` because it did not use an approved private link.*

This is the most useful negative test for Key Vault. The same identity was able to list secret objects before the change, but after the change the request was rejected specifically due to the network configuration. This shows that the new network control adds protection independently of RBAC.

### 7.6 Application functionality after the changes

To check whether ForgeTask still worked, I used a test account to exercise the signup and login flow.

<!-- Replace image-15.png with a sanitized screenshot (no visible password), then uncomment the next Markdown image line. -->
<!-- ![ForgeTask signup test with synthetic data](image-15.png) -->

*Figure 17 — Signup form used for the test. The original screenshot must be sanitized before being included in the public report.*

![ForgeTask dashboard reached during the functional test](image-16.png)

*Figure 18 — ForgeTask dashboard displayed after the reported signup/login test.*

The dashboard and my reported functional test indicate that the application remained usable. To make the CSI-specific test conclusive, I still need to record a backend rollout after lockdown, the new pod's Ready status and its fresh CSI mount status. A separate logout result is also not captured here.

**Actual implementation time: 3 hours.**

## 8. Final validation summary

The following table consolidates the earlier test labels into one consistent set of final acceptance tests. It distinguishes observed results from configuration evidence and remaining verification tasks.

| Test | Expected outcome | Actual result / evidence | Status |
|---|---|---|---|
| PostgreSQL endpoint | Approved and Succeeded | Figure 3 | Pass |
| PostgreSQL DNS | Private IP in endpoint subnet | 10.10.2.4, Figure 4 | Pass |
| PostgreSQL TCP | Port 5432 reachable privately | Figure 5 | Pass |
| PostgreSQL firewall removal | Broad Azure-services rule removed | Figure 7 and Terraform | Pass |
| PostgreSQL public access | Disabled | `postgres.tf` and successful infrastructure workflow; separate live check not captured | Configured |
| PostgreSQL external negative test | External database connection rejected for network reasons | Not captured | Pending evidence |
| Key Vault endpoint | Approved and Succeeded | Figure 10 | Pass |
| Key Vault DNS and TCP | Private IP and port 443 reachable | 10.10.2.5, Figures 11–12 | Pass |
| Key Vault public access | Disabled; default deny; no bypass | Figures 15–16 and Terraform | Pass |
| External Key Vault data-plane access | Network policy rejects the previously allowed identity | `ForbiddenByConnection`, Figure 16 | Pass |
| Existing CSI mount | Mounted: true | Figure 13 | Pass (existing mount) |
| Fresh CSI mount after lockdown | New backend pod becomes Ready and mounts secrets | Fresh rollout evidence not captured | Pending evidence |
| Application functionality | Synthetic signup, login and logout | Signup/login reported, Figures 17–18; logout not captured | Partial |
| Infrastructure CI/CD | Plan and apply succeed on main | GitHub Actions infrastructure run `46497500675` | Pass |
| Application redeployment | Build/deploy workflow succeeds after lockdown | No post-change application deployment run identified in the reviewed history | Pending evidence |

The infrastructure implementation was merged through [PR #1](https://github.com/varfmx21/azure-iac/pull/1). The [pull request plan](https://github.com/varfmx21/azure-iac/actions/runs/46497342858) and [main infrastructure workflow](https://github.com/varfmx21/azure-iac/actions/runs/46497500675) succeeded, including the apply step on main. The provider lock file is versioned, and local Terraform plan/state files are excluded through `.gitignore`.

## 9. Operational considerations and residual risk

Disabling public access to Key Vault affects data-plane operations such as listing or updating secrets. Authorized administrators can still manage resource configuration through Azure Resource Manager. For future secret management, I need a controlled administrative access procedure. I deferred a permanent VPN or management VM because of the student budget and project scope. Private endpoints and DNS zones also introduce recurring costs even when AKS is stopped.

The exposure identified in R-03 has been reduced for PostgreSQL and Key Vault, but the residual risk is not zero. Workloads with reachability inside the VNet can still attempt to connect to the private endpoints. A compromised identity, excessive privileges or an application vulnerability could still result in unauthorized access. The remaining public interfaces, including ACR and the AKS API server, require separate decisions and controls.

My next step is NS-1: define allowed communication flows, apply network segmentation and test that unauthorized workload traffic is blocked. I will reassess the likelihood and impact of R-03 after completing the outstanding tests and complementary controls rather than assigning a residual risk score without evidence.

## 10. Learning reflection and implementation time

Through this implementation I learned how Private Link, private endpoint network interfaces and Private DNS zones work together. I also learned to distinguish DNS resolution from TCP connectivity, service availability, authentication and authorization. The stopped database during my initial test was a practical example of why these layers should be checked independently.

I selected a solution that preserved the existing application and identity configuration while reducing public network exposure. I used an incremental deployment approach, validated positive and negative outcomes, and kept the implementation in Terraform for reproducibility. The remaining validation gaps and residual risks are documented above instead of treating a working deployment as proof of complete security.

| Implementation activity | Actual time recorded |
|---|---:|
| PostgreSQL private connectivity and firewall changes | 3 hours |
| Key Vault private connectivity and network lockdown | 2 hours |
| **Total** | **6 hours** |

## 11. References

- [Microsoft Cloud Security Benchmark v2 — Network Security](https://learn.microsoft.com/en-us/security/benchmark/azure/mcsb-v2-network-security)
- [Azure Database for PostgreSQL Flexible Server — Private Link](https://learn.microsoft.com/en-us/azure/postgresql/network/concepts-networking-private-link)
- [Azure Private Endpoint DNS configuration](https://learn.microsoft.com/en-us/azure/private-link/private-endpoint-dns)
- [Terraform AzureRM Private Endpoint](https://registry.terraform.io/providers/hashicorp/azurerm/4.71.0/docs/resources/private_endpoint)
- [Integrate Key Vault with Azure Private Link](https://learn.microsoft.com/en-us/azure/key-vault/general/private-link-service)
- [Configure Key Vault network security](https://learn.microsoft.com/en-us/azure/key-vault/general/network-security)
- [AKS Secrets Store CSI Driver identity access](https://learn.microsoft.com/en-us/azure/aks/csi-secrets-store-identity-access)
