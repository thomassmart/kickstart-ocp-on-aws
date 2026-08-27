# Security

This repository is a lab kickstart for self-managed OpenShift on AWS. Do not treat it as a hardened production installer.

## Secrets that must never be committed

Keep these on your machine only (they are gitignored):

- `quickstart.yaml` — may contain AWS access key IDs and local paths
- `deploy/.env` — AWS keys, pull secret JSON, SSH public key
- `pull-secret.txt` / any pull-secret file
- `deploy/cluster/` — kubeconfig, `kubeadmin-password`, TLS keys, installer state
- `deploy/secrets/` — generated ACS cluster registration secrets

If you accidentally commit a secret, rotate it immediately (AWS keys, pull secret, cluster credentials) and assume it is compromised.

## Reporting a vulnerability

Open a private GitHub security advisory on this repository, or contact the maintainer. Do not file a public issue that includes credentials, kubeconfigs, or pull secrets.
