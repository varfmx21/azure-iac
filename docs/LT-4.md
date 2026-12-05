# LT-4 — Enable network logging for security investigation

**Project:** ForgeTask — Security Engineering (Yellow Team), Fontys AV-CSP  
**Benchmark:** Microsoft Cloud Security Benchmark v2 (preview)  
**Status:** Design prepared; implementation and validation pending  
**Implementation time:** [Record actual time.]  
**Related controls:** NS-1, NS-2, NS-6, PA-1; supporting LT-3, LT-5 and LT-6.

## 1. Problem and security objective

My previous security controls limit public access, workload communication and administrative permissions. However, prevention alone does not tell me whether an attack was attempted, what network path was used, or whether the attacker reached a sensitive service. During Hacking Week I need to monitor ForgeTask availability, recognize suspicious activity and provide evidence to the Blue Team for further investigation.

I want to retain the WAF, private endpoints, Cilium policies and RBAC boundaries already implemented. My focus is the cloud environment and network paths, not a claim that the SaaS code is fully secured. I will provide a defined public target and ordinary synthetic application accounts. Any additional assumed-breach access requires a separately approved and isolated scenario.

## 2. Research and design decision

| Alternative | Advantages and limitations | Decision |
|---|---|---|
| WAF logs only | HTTP-layer detection already available; no internal flow or Kubernetes audit visibility | Retain, insufficient alone |
| Azure Network Watcher VNet flow logs | L4 flow metadata and raw evidence in storage; does not observe every pod-local or Cilium-denied packet | Selected |
| Traffic Analytics | Aggregates network flows for KQL; incurs additional cost and requires a supported workspace region | Conditional; Denmark East workspace not listed as supported destination at research time |
| Kubernetes API audit and Key Vault audit | Evidence of administrative actions and secret access metadata; not pod packet logs | Selected as complementary LT-3 coverage |
| AKS ACNS + ContainerNetworkLog | Workload-level flow observation and forwarding, including selected dropped flows; extra cost, version and deployment constraints | Conditional if preflight and regression tests pass |
| Azure Firewall or full SIEM deployment | Additional visibility/egress enforcement and correlation; more infrastructure and costs | Deferred; coordinate with existing Blue Team SOC |

I selected the existing Log Analytics workspace as the central destination for resource diagnostics. I will store raw VNet flow logs in a separate account, never the Terraform state account. Traffic Analytics requires a destination workspace in a supported region; the Microsoft matrix lists Denmark East for flow logging and Traffic Analytics but not as a workspace destination. I will first confirm the actual workspace region. I will not move the existing workspace or create another without verifying the budget and institutional requirements.

## 3. MCSB v2 mapping

| Control | Implementation scope | Status |
|---|---|---|
| LT-4.1 — Enable network security logging and monitoring | Existing WAF logs, new VNet flow logs, optional AKS network flow logs and Traffic Analytics | WAF configuration exists; new collection and ingestion pending |
| LT-3 — Logging for security investigation | AKS administrative audit and API server, Key Vault AuditEvent; Azure Activity Log queried separately | Pending validation |
| LT-5 — Centralize log management and analysis | Reuse Log Analytics, share authorized read access with Blue Team | Pending |
| LT-6 — Log retention | Workspace 30-day configuration; raw evidence retention and restricted storage access | Verify actual settings and preserve incidents |

Azure Firewall is not deployed; firewall and DNS proxy logging are therefore not applicable to my present design. DNS query-level logging is not part of this initial implementation. Full LT-4 coverage is not claimed.

## 4. Target design

```mermaid
flowchart LR
    R[Authorized Red Team] -->|HTTPS| W[Application Gateway WAF]
    W --> F[AKS frontend]
    W --> B[AKS backend]
    F --> B
    B --> P[PostgreSQL private endpoint]
    C[Node CSI provider] --> K[Key Vault private endpoint]
    W -. access and WAF logs .-> L[Existing Log Analytics]
    A[AKS API audit] -.-> L
    K -. audit metadata .-> L
    V[Network Watcher VNet flows] -.-> S[Dedicated flow log storage]
    S -. optional Traffic Analytics .-> T[Supported workspace]
    N[Optional ACNS Cilium flows] -.-> L
    L --> SOC[Authorized Yellow / Blue Team]
    S --> SOC
```

| Data source | Evidence / limitation |
|---|---|
| AGWAccessLogs | HTTP requests and status; a 403 is not necessarily a WAF block |
| AGWFirewallLogs | Rule matches and blocking decisions; correlate by transaction ID |
| Raw VNet flow logs | IPs, ports, protocol and flow outcome at supported capture points |
| AKSAuditAdmin | Kubernetes API operations except get/list; not application or shell command history |
| AKS API server logs | Control-plane diagnostics |
| AZKVAuditLogs | Key Vault operation metadata and authorization outcomes |
| ContainerNetworkLogs (optional) | Selected Cilium observations; coverage and forwarding must be tested |
| Azure Activity Log | ARM management events; queried separately unless export is configured |

## 5. Validation plan

I will use a known UTC time and a harmless positive or negative action for each test. I will capture the source action, destination and log timestamp, then record the observed result. A configured diagnostic setting, successful Terraform apply or empty query is not proof of collection.

| Test | Expected outcome | Actual result |
|---|---|---|
| LT4-T01 | Inventory: existing workspace, WAF settings, AKS network and monitoring add-ons | Pending |
| LT4-T02 | AKS and Key Vault diagnostic settings applied, no replacement of infrastructure | Pending |
| LT4-T03 | Known HTTPS request and approved NS-6 marker appear in access/WAF logs; correlate transaction | Pending |
| LT4-T04 | Raw VNet flow blob contains recent known traffic; optional TA ingestion validated separately | Pending |
"this is the file path to view raw logs from the vnet flow docs/PT1H.json"
| LT4-T05 | Harmless ConfigMap create/delete appears in AKSAuditAdmin | Pending |
| LT4-T06 | Key Vault audit event appears after an authorized request or expected network denial | Pending |
| LT4-T07 | Optional ACNS shows allowed application flow and an existing-policy drop; otherwise document local-only diagnostic / blind spot | Pending |
| LT4-T08 | Blue Team can query approved logs without admin permissions; incident notification dry run | Pending |
| LT4-T09 | Public HTTPS, login, gateway backend health and previous protections remain operational | Pending |

## 6. Implementation and evidence

### 6.1 AS-IS analysis

I will inspect the current workspace region, resource diagnostic categories, Network Watcher configuration and Cilium/ACNS status before making changes.

[Insert Figure 1 — Existing monitoring and resource inventory. Explain which sources are already configured and which are missing.]

log analytics existing:
"Name                           Location     Retention
-----------------------------  -----------  -----------
law-forgetask-security-w9lsxv  denmarkeast  30"

this is the resources that i have and what can i activate:

"=== /subscriptions/50f61f7d-a424-49e8-90f6-2c2c6c79c985/resourcegroups/rg-forgetask-baseline/providers/Microsoft.ContainerService/managedClusters/aks-forgetask-baseline ===
Name                                 Type
-----------------------------------  -------
kube-apiserver                       Logs
kube-audit                           Logs
kube-audit-admin                     Logs
kube-controller-manager              Logs
kube-scheduler                       Logs
cluster-autoscaler                   Logs
cloud-controller-manager             Logs
guard                                Logs
csi-azuredisk-controller             Logs
csi-azurefile-controller             Logs
csi-snapshot-controller              Logs
fleet-member-agent                   Logs
fleet-member-net-controller-manager  Logs
fleet-mcs-controller-manager         Logs
karpenter-events                     Logs
AllMetrics                           Metrics
=== /subscriptions/50f61f7d-a424-49e8-90f6-2c2c6c79c985/resourceGroups/rg-forgetask-baseline/providers/Microsoft.KeyVault/vaults/kv-forgetask-secrets ===
Name                          Type
----------------------------  -------
AuditEvent                    Logs
AzurePolicyEvaluationDetails  Logs
AllMetrics                    Metrics
=== /subscriptions/50f61f7d-a424-49e8-90f6-2c2c6c79c985/resourceGroups/rg-forgetask-baseline/providers/Microsoft.Network/applicationGateways/agw-forgetask-waf ===
Name                              Type
--------------------------------  -------
ApplicationGatewayAccessLog       Logs
ApplicationGatewayPerformanceLog  Logs
ApplicationGatewayFirewallLog     Logs
AllMetrics                        Metrics"

then i have this other:

"❯ Finalmente:
az aks show \
  -g "$RG" -n "$AKS" \
  --query '{
    Version:kubernetesVersion,
    Dataplane:networkProfile.networkDataplane,
    AdvancedNetworking:networkProfile.advancedNetworking,
    Monitoring:addonProfiles.omsagent
  }' \
  -o json

kubectl get nodes
kubectl get daemonsets -n kube-system

az network watcher list \
  --query '[].{
    Name:name,
    RG:resourceGroup,
    Location:location
  }' \
  -o table


Captura estos resultados como evidencia AS-IS.
zsh: command not found: Finalmente:
{
  "AdvancedNetworking": {
    "enabled": false,
    "observability": {
      "enabled": false
    },
    "performance": {
      "accelerationMode": "None"
    },
    "security": {
      "advancedNetworkPolicies": "None",
      "enabled": false,
      "transitEncryption": null
    }
  },
  "Dataplane": "cilium",
  "Monitoring": null,
  "Version": "1.36"
}
NAME                             STATUS   ROLES    AGE     VERSION
aks-system-16925853-vmss000009   Ready    <none>   4h16m   v1.36.4
NAME                                       DESIRED   CURRENT   READY   UP-TO-DATE   AVAILABLE   NODE SELECTOR              AGE
aks-secrets-store-csi-driver               1         1         1       1            1           <none>                     27d
aks-secrets-store-csi-driver-windows       0         0         0       0            0           <none>                     27d
aks-secrets-store-provider-azure           1         1         1       1            1           kubernetes.io/os=linux     27d
aks-secrets-store-provider-azure-windows   0         0         0       0            0           kubernetes.io/os=windows   27d
azure-cns                                  1         1         1       1            1           <none>                     37d
azure-cns-win                              0         0         0       0            0           <none>                     37d
azure-ip-masq-agent                        1         1         1       1            1           <none>                     37d
cilium                                     1         1         1       1            1           <none>                     2d11h
cloud-node-manager                         1         1         1       1            1           <none>                     37d
cloud-node-manager-windows                 0         0         0       0            0           <none>                     37d
csi-azuredisk-node                         1         1         1       1            1           <none>                     37d
csi-azuredisk-node-win                     0         0         0       0            0           <none>                     37d
csi-azurefile-node                         1         1         1       1            1           <none>                     37d
csi-azurefile-node-win                     0         0         0       0            0           <none>                     37d
windows-kube-proxy-initializer             0         0         0       0            0           <none>                     37d
Name                               RG                Location
---------------------------------  ----------------  ------------------
NetworkWatcher_germanywestcentral  NetworkWatcherRG  germanywestcentral
NetworkWatcher_norwayeast          NetworkWatcherRG  norwayeast
NetworkWatcher_denmarkeast         NetworkWatcherRG  denmarkeast
zsh: command not found: Captura"

### 6.2 Diagnostic settings and raw network flow logs

I will add `terraform/logging.tf` using the existing workspace and a dedicated storage account. I will configure VNet flow logging as an authorized administrator because Network Watcher may be outside the project RG. I will record the exact CLI command and flow-log ID for reproducibility; future migration to Terraform requires import, not creation of a duplicate. I will not broaden the pipeline privileges to manage the regional Network Watcher.

[Insert Figure 2 — Reviewed Terraform plan and apply. Explain actual resource changes.]

[Insert Figure 3 — Enabled VNet flow log, storage target and retention. Record whether Traffic Analytics is enabled and destination region.]

### 6.3 AKS internal monitoring (conditional)

If ACNS is supported by my subscription, region and current version, and node capacity and cost permit it, I will use a ContainerNetworkLog filter for ForgeTask ingress and egress. This is observation, not a new allow policy. I will check forwarding and query results, then repeat application and network-policy regression tests. I will not enable experimental changes shortly before Hacking Week if they threaten availability.

[Insert Figure 4 — Actual ACNS state, filter status, ingestion evidence or reason for deferral.]

## 7. Security testing and SOC handoff

[Insert Figure 5 — WAF transaction correlation and HTTPS response.]

[Insert Figure 6 — VNet flow record with expected source/destination and UTC timestamp.]

[Insert Figure 7 — Kubernetes audit event for my disposable test ConfigMap.]

[Insert Figure 8 — Key Vault audit event without secret content.]

[Insert Figure 9 — Optional internal flow observation and existing-policy drop.]

[Insert Figure 10 — Blue Team read-only access and incident notification test.]

I will use the separate `SOC-queries.kql` file to inspect WAF decisions, HTTP error trends, audit activity, optional Traffic Analytics and Cilium flow logs. I will only share sanitized results and necessary case metadata. A log record is an observation, not automatically a confirmed breach. For each incident I will record UTC time, source, resource, action, result, relevant transaction/audit ID, initial severity, and actions taken by the Blue Team and me.

## 8. Validation summary

[Update each test from section 5 with observed result, timestamp and figure. Mark unexecuted or inconclusive tests explicitly. Record ingestion delay and source gaps.]

## 9. Residual risks and operational considerations

- VNet flow logs capture supported Azure network paths, not all intra-node traffic or Cilium drops. Private endpoint NIC capture is not supported; source-side flow evidence may be available.
- AKS audit does not capture every application action or process execution. The admin audit category excludes get/list, so read-only reconnaissance may be missed. Full audit can be enabled for the exercise if its volume and sensitivity are acceptable.
- WAF logs do not prove application compromise and cannot detect all attacks. DNS query-level and full runtime process visibility remain gaps. A private endpoint is not a replacement for authentication.
- Optional ACNS depends on availability, capacity and cost. Local Cilium inspection is transient and cannot be described as continuous centralized monitoring.
- The infrastructure Contributor can change or delete monitoring in the project RG; independent immutable storage/SOC export is not implemented. My ordinary test accounts and Red Teamers must not have Azure or Kubernetes administrative credentials.
- The lab CA must be distributed separately through an approved channel; no private keys or real user data are shared. Public test scope is the application gateway, not Azure-managed services, other subscriptions or Fontys infrastructure.
- Logs may contain IP addresses, request parameters, identity metadata or sensitive details. Retention and access must be approved; never put raw logs in a public GitHub repository.
- Logging incurs costs and can be delayed. Daily caps can stop ingestion, so budget alerts and visibility checks are preferable to an unexpectedly low cap during testing.

## 10. Learning reflection and implementation time

**LO3 — Security Specialist:** I will explain the difference between HTTP logs, L4 flow metadata, Kubernetes API audit and runtime observations. I will demonstrate how I distinguish a WAF block, a Cilium drop, an authorization denial and a service outage. I will correlate known events using timestamps and IDs.

**LO4 — Professional standard:** I selected a layered monitoring design based on the scope, budget, regional capabilities and institutional constraints. I will validate data collection and availability before handing the environment to the Red Team, coordinate with the Blue Team, document residual gaps and preserve evidence for the Hacking Week report.

**Actual time:** [Record actual research, implementation and troubleshooting time; do not count estimates as completed work.]

## 11. Official references

- MCSB v2 LT-4: https://learn.microsoft.com/en-us/security/benchmark/azure/mcsb-v2-logging-threat-detection#lt-4-enable-network-logging-for-security-investigation
- VNet flow logging and region matrix: https://learn.microsoft.com/en-us/azure/network-watcher/vnet-flow-logs-overview
- Flow log management: https://learn.microsoft.com/en-us/azure/network-watcher/vnet-flow-logs-manage
- Traffic Analytics schema: https://learn.microsoft.com/en-us/azure/network-watcher/traffic-analytics-schema
- AKS monitoring: https://learn.microsoft.com/en-us/azure/aks/monitor-aks
- AKS container network logs: https://learn.microsoft.com/en-us/azure/aks/how-to-configure-container-network-logs
- Log Analytics permissions: https://learn.microsoft.com/en-us/azure/azure-monitor/logs/manage-access
- Azure penetration testing rules: https://learn.microsoft.com/en-us/azure/security/fundamentals/pen-testing
