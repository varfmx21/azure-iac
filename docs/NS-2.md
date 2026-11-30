## 1. Problem
The existing AKS workload uses Azure Database for PostgreSQL Flexible Server and Azure Key Vault. Terraform declares public database access and an allow-azure-services firewall rule (0.0.0.0 to 0.0.0.0), which admits network connections from Azure services beyond this subscription, subject to database authentication.

The porposal iteration to secure this isolating PostregSQL and Key Vault while preserving the logic of the app. the Fontys tenant restrictions are safe.

## 2. Desicion
| Alternative | Trade-off | Proposed decision |
|---|---|---|
| Public access with IP firewall | Minimal changes; depends on stable trusted egress addresses; retains public service exposure | Fallback only if private endpoints are blocked |
| Service endpoints | Subnet-based access to compatible public service endpoints over Azure backbone; not a resource-specific private IP | Not selected for this iteration |
| Private Link + private DNS | Resource-specific private IP, can disable public access, additional DNS and recurring costs | Selected for PostgreSQL and Key Vault, subject to validation |
| PostgreSQL VNet integration | Private networking in delegated subnet; existing public-mode server would require a migration/redeployment approach | Not selected; avoid unnecessary database replacement |

## 3. MSCB v2 mapping
| Subcontrol | Proposed implementation | Status |
|---|---|---|
| NS-2.1 | Private endpoints, linked private DNS zones, disable public access | Planned |
| NS-2.2 | Existing AKS VNet integration; dedicated endpoint subnet | Planned |
| NS-2.3 | Remove broad PostgreSQL firewall rule; disable public access on database and vault | Planned |

* Theres another subcontrol in NS-2, this is the NS-2.4 Network Security Perimeter, but this is out of scope based on my report, extra complexity and costs.

## 4. Target Design
![alt text](ns-2-arq.png)
Private endpoints are NICs, private DNS resolves them to the endpoint IP inside the VNet. Private access complements rather than replaces authentication, authorization and TLS.

Deferred: ACR private access requires Premium and a runner with private connectivity; AKS API restriction requires a deployment access plan

## 5. Validation Plan

| ID | Test | Expected outcome | Actual / evidence |
|---|---|---|---|
| NS2-T01 | Inspect both endpoint connection states | Approved / Succeeded | TBD |
| NS2-T02 | Resolve original service FQDNs from AKS | IPs match private endpoint NICs | TBD |
| NS2-T03 | Test PostgreSQL connection from AKS and synthetic signup/login | Success | TBD |
| NS2-T04 | Verify database public network disabled and test connection from an external network | External PostgreSQL session cannot be established | TBD |
| NS2-T05 | Restart backend in approved maintenance window to force a fresh CSI mount | Backend becomes Ready and app functions | TBD |
| NS2-T06 | Confirm vault public network disabled; test a known-authorized identity from outside the VNet | Data-plane access rejected by network policy, not merely missing RBAC | TBD |
| NS2-T07 | Run existing deployment pipeline | Rollouts succeed without reverting network controls | TBD |

## 5. Official references
- MCSB v2 Network Security — NS-

tests:
Test NS2-T01 — DNS Resolution
echo "$KV_HOST"
psql-forgetask-w9lsxv.postgres.database.azure.com
kv-forgetask-secrets.vault.azure.net

results:
"
❯ kubectl exec -n forgetask ns2-diagnostics -- \
  nslookup "$DB_HOST"

Server:		10.20.0.10
Address:	10.20.0.10:53

Non-authoritative answer:
psql-forgetask-w9lsxv.postgres.database.azure.com	canonical name = psql-forgetask-w9lsxv.privatelink.postgres.database.azure.com
Name:	psql-forgetask-w9lsxv.privatelink.postgres.database.azure.com
Address: 9.205.31.118

Non-authoritative answer:
psql-forgetask-w9lsxv.postgres.database.azure.com	canonical name = psql-forgetask-w9lsxv.privatelink.postgres.database.azure.com

❯ kubectl exec -n forgetask ns2-diagnostics -- \
  nslookup "$KV_HOST"
Server:		10.20.0.10
Address:	10.20.0.10:53

Non-authoritative answer:
kv-forgetask-secrets.vault.azure.net	canonical name = data-prod-dke.vaultcore.azure.net
data-prod-dke.vaultcore.azure.net	canonical name = data-prod-dke-region.vaultcore.azure.net
data-prod-dke-region.vaultcore.azure.net	canonical name = dke.prd.r.kv.aadg.msidentity.com
dke.prd.r.kv.aadg.msidentity.com	canonical name = dke.tm.prd.r.kv.aadg.trafficmanager.net

Non-authoritative answer:
kv-forgetask-secrets.vault.azure.net	canonical name = data-prod-dke.vaultcore.azure.net
data-prod-dke.vaultcore.azure.net	canonical name = data-prod-dke-region.vaultcore.azure.net
data-prod-dke-region.vaultcore.azure.net	canonical name = dke.prd.r.kv.aadg.msidentity.com
dke.prd.r.kv.aadg.msidentity.com	canonical name = dke.tm.prd.r.kv.aadg.trafficmanager.net
Name:	dke.tm.prd.r.kv.aadg.trafficmanager.net
Address: 9.205.50.143
Name:	dke.tm.prd.r.kv.aadg.trafficmanager.net
Address: 9.205.39.24
Name:	dke.tm.prd.r.kv.aadg.trafficmanager.net
Address: 9.205.50.142
"

confirms that the connectivity is reacheable 

Test NS2-T02 — TCP Connectivity:
"
❯ kubectl exec -n forgetask ns2-diagnostics -- \
  nc -zv -w 5 "$DB_HOST" 5432
nc: psql-forgetask-w9lsxv.postgres.database.azure.com (9.205.31.118:5432): Connection timed out
command terminated with exit code 1
❯ kubectl exec -n forgetask ns2-diagnostics -- \
  nc -zv -w 5 "$KV_HOST" 443
kv-forgetask-secrets.vault.azure.net (9.205.50.142:443) open
"

New things:
"# Private DNS zone for PostgreSQL Flexible Server.

resource "azurerm_private_dns_zone" "postgres" {
  name                = "privatelink.postgres.database.azure.com"
  resource_group_name = azurerm_resource_group.rg.name
}"

PostgreSQL Flexible Server	privatelink.postgres.database.azure.com
Key Vault	privatelink.vaultcore.azure.net
Blob Storage	privatelink.blob.core.windows.net
Container Registry	privatelink.azurecr.io
# reference: https://learn.microsoft.com/en-us/azure/private-link/private-endpoint-dns?utm_source=chatgpt.com

create new resources:

link terraform tfstate from the cloud one and plan and apply it. 4 resources create

![image from command "terraform -chdir=terraform apply ns2.tfplan"](image.png)

now we can see our private endpoint and what ip contains from the subnet we assign
![image from private link validation](image-1.png)

re test t01 dns resolution
![ip from teh subnet and not from the public one](image-2.png)

we can confirm the Address: 10.10.2.4 ip is now from the subnet

![TCP Connectivity (retest)](image-3.png)

and now we can reach the tcp connection with the DNS resolution in place

![eliminate firewall rule](image-4.png)

![terraform delete that firewall rule](image-5.png)

then we delete this line in postgres terraform file "public_network_access_enabled = false"

Before implementing private connectivity, I performed a network assessment using Azure CLI and a temporary diagnostic pod deployed inside the AKS cluster.

### Baseline results

| Test ID | Target | Observed result |
|---|---|---|
| NS2-T01 | PostgreSQL DNS | Resolved to public IP 9.205.31.118 |
| NS2-T01 | Key Vault DNS | Resolved to public IP addresses |
| NS2-T02 | PostgreSQL TCP 5432 | Connection timed out |
| NS2-T02 | Key Vault TCP 443 | Connection established |

Both the existing virtual network and PostgreSQL Flexible Server are deployed in Denmark East.

The virtual network uses Azure-provided DNS because no custom DNS servers are configured.

### Analysis

Successful DNS resolution does not guarantee network connectivity. Although the PostgreSQL hostname returned a Private Link CNAME, its final address was public.

The PostgreSQL TCP connection timed out. The root cause was beacuase i didnt start the sql server yet lol

PostgreSQL had public network access enabled and a firewall rule allowing connections from Azure services. Key Vault also had public network access enabled, while authorization was managed through Azure RBAC.

### Design decision

I selected Azure Private Link to reduce the network exposure of PostgreSQL and Key Vault without replacing the existing PaaS resources.

A dedicated subnet using 10.10.2.0/27 will host the private endpoint interfaces. Private DNS zones provide private name resolution preserving the original service hostnames.

### References

- Microsoft Cloud Security Benchmark v2 — Network Security: https://learn.microsoft.com/en-us/security/benchmark/azure/mcsb-v2-network-security
- PostgreSQL Flexible Server Private Link: https://learn.microsoft.com/en-us/azure/postgresql/network/concepts-networking-private-link
- Azure Private Endpoint DNS: https://learn.microsoft.com/en-us/azure/private-link/private-endpoint-dns
- Terraform AzureRM Private Endpoint: https://registry.terraform.io/providers/hashicorp/azurerm/4.71.0/docs/resources/private_endpoint

### Implementation and evidence

Status: COmplete

Actual implementation time: 3hr

Residual risk: None

Now this is the diagram to protect our key vault
![deep protection](image-6.png)

this result in case protection if an attacker got a identity with key vault permissions, they still need to get trough a service with a authorized network, and if they have it , need to auth and check if they have sufficient permissions

![create resources for key vault in terraform](image-7.png)

then we create our 3 others resources (dns zone, the link and the actual private endppoint)

![private endpoint succesfull](image-8.png)

now the private endpoint is succesfull

test t05 - dns resolution

![dns resolution](image-9.png)

now we can see a ip from Address: 10.10.2.5 inside our subnet taht before was 9.205.50.142

NS2-T06 — TCP Connectivity

![tcp connectivity to the private ip](image-10.png)

connect to the tcp connection from the private ip

NS2-T07 — CSI Driver Functionality
![csi driver succesfully](image-11.png)

we can ensure our csi driver that we implemented before in BoK Poc to put some secrets inside key vault and delete it from the manifest so kubernetes can exchange the secrets using a worlkload identity so key vault can give him acces to the secrets

in this case the new connection fromt the pruvate endpoint is running and dont change the csi dirver funcitonallity beacuse of the mounted in true for the backend

![cuantity of secrets in key vault from me in cli using the user normal](image-12.png)

now we can see 4 secrets in key vault

![change the permissions to lock the key vault from others public](image-13.png)

NS2-T09 — External Access Denied

![no permissions to see the cuantity if secrets](image-14.png)

now we cant view the cuantity of secrets inside the key vault

NS2-T10 — Fresh Secrets Mount

now we need to prove the pods can actually reach the key vault with all these restrictions

![signup](image-15.png)
![login succesfull](image-16.png)

Administration considerations

Disabling public network access restricts Key Vault data-plane operations from external networks.

Azure Resource Manager control-plane operations remain available to authorized administrators.

A permanent administrative VPN or management VM is deferred due to the academic project scope and Azure for Students budget. Future secret management requires a controlled administrative access procedure.

Residual risks

Private Link does not provide complete workload microsegmentation. Other workloads with network reachability may attempt connections to the private endpoint.

Implementation time

Actual time spent: 2hr

References

Microsoft Cloud Security Benchmark v2 — Network Security: https://learn.microsoft.com/en-us/security/benchmark/azure/mcsb-v2-network-security

Integrate Key Vault with Azure Private Link: https://learn.microsoft.com/en-us/azure/key-vault/general/private-link-service

Configure Key Vault network security: https://learn.microsoft.com/en-us/azure/key-vault/general/network-security

