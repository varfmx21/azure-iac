#!/usr/bin/env python3
"""Read-only public Azure Retail Prices API. Lists candidate EUR consumption meters, not a quotation."""
import csv, json, sys, urllib.parse, urllib.request
from datetime import datetime, timezone
region = 'denmarkeast'
queries = {
    'AKS node': f"armRegionName eq '{region}' and armSkuName eq 'Standard_DS2_v2' and serviceName eq 'Virtual Machines'",
    'Application Gateway': f"armRegionName eq '{region}' and serviceName eq 'Application Gateway'",
    'PostgreSQL': f"armRegionName eq '{region}' and serviceName eq 'Azure Database for PostgreSQL'",
    'ACR': f"armRegionName eq '{region}' and serviceName eq 'Container Registry'",
    'ACNS': "serviceName eq 'Advanced Container Networking Services'",
    'Private Link / VNet': f"armRegionName eq '{region}' and serviceName eq 'Virtual Network'",
    'Public IP': f"armRegionName eq '{region}' and serviceName eq 'IP Addresses'",
    'Load Balancer': f"armRegionName eq '{region}' and serviceName eq 'Load Balancer'",
    'DNS': "serviceName eq 'Azure DNS'",
    'Key Vault': f"armRegionName eq '{region}' and serviceName eq 'Key Vault'",
    'Log Analytics': f"armRegionName eq '{region}' and serviceName eq 'Log Analytics'",
    'Azure Monitor': f"armRegionName eq '{region}' and serviceName eq 'Azure Monitor'",
    'Network Watcher': f"armRegionName eq '{region}' and serviceName eq 'Network Watcher'",
    'Storage and disks': f"armRegionName eq '{region}' and serviceName eq 'Storage'",
}
cols=['checkedUtc','group','armRegionName','serviceName','productName','skuName','armSkuName','meterName','meterId','retailPrice','currencyCode','unitOfMeasure','tierMinimumUnits','effectiveStartDate','isPrimaryMeterRegion']
w=csv.DictWriter(sys.stdout,fieldnames=cols,extrasaction='ignore'); w.writeheader()
checked=datetime.now(timezone.utc).isoformat()
for label,flt in queries.items():
    url='https://prices.azure.com/api/retail/prices?'+urllib.parse.urlencode({'currencyCode':"'EUR'",'$filter':flt+" and priceType eq 'Consumption'"})
    seen=0
    try:
        while url:
            with urllib.request.urlopen(url,timeout=40) as response: data=json.load(response)
            for item in data.get('Items',[]):
                w.writerow({'checkedUtc':checked,'group':label,**item});seen+=1
            url=data.get('NextPageLink')
        print(f'{label}: {seen} candidate meters',file=sys.stderr)
    except Exception as e: print(f'{label}: ERROR {e}',file=sys.stderr)
    if not seen: print(f'{label}: no match; check service/meter name, Global region and offer in Azure calculator.',file=sys.stderr)
