az network application-gateway stop \
  -g rg-forgetask-baseline \
  -n agw-forgetask-waf

az aks stop -g rg-forgetask-baseline -n aks-forgetask-baseline

az postgres flexible-server stop -g rg-forgetask-baseline -n psql-forgetask-w9lsxv