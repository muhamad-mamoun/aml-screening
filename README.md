# AML Screening Deployment

This project deploys AML Screening on Kubernetes, next to SAS Viya. Everything is built with Kustomize into one file, `site.yaml`.

It is a template. Copy it for each customer and replace the placeholders in your copy. Never commit real passwords to the template.

## What gets deployed

| Service | Port | Public path | Purpose |
|---|---|---|---|
| `aml-screening-name-screening` | 8081 | `/screening` | Online name screening |
| `aml-screening-adhoc-notifier` | 8083 | `/adhoc` | Ad hoc alerts |
| `aml-screening-batch-screening` | 8184 | `/batchnotifier` | Batch screening |
| `aml-screening-disposition-feedback` | 8082 | `/dispositionfeedback` | Sends alert decisions back to the calling system |
| `aml-screening-online-notifier` | 8183 | none | Sends online alerts to SAS |
| `aml-screening-offline-notifier` | 8186 | none | Sends offline alerts to SAS |
| `aml-screening-swift-gateway` | 8087 | none | SWIFT messages |
| `aml-screening-swift-notifier` | 8088 | none | SWIFT alerts |
| `aml-screening-solr-server` | 8983 | `/solr` | Search index |
| `aml-screening-zookeeper-server` | 2181 | none | Solr coordination |

Two jobs support Solr:

- `aml-screening-solr-initialization` runs on deployment. It uploads the Solr configuration and creates the collections.
- `aml-screening-solr-import` runs every day at 04:00. It loads data from the databases into Solr.

## Folders

| Folder | Content |
|---|---|
| `kustomization.yaml` | Start here: selects what is deployed |
| `configuration/` | Application settings, passwords, registry login, certificates |
| `base/` | The services |
| `overlays/` | Public access, Java truststore, SWIFT storage, OpenShift |
| `examples/` | Image registry, storage classes, network extras, node tolerations |
| `images/solr/` | Files to build the Solr image |

## Before you start

You need:

- `kubectl`, `kustomize` and `docker` (or `podman`), and Java 21 to encrypt the passwords
- SAS Viya running, and its public hostname resolving **from inside the cluster**
- The AML and SAS PostgreSQL databases, reachable from the cluster
- An image registry holding the application images and ZooKeeper
- A storage class for single-node volumes (RWO) and one for shared volumes (RWX)
- Access to the shared storage that SAS Studio uses for data. The import job writes its logs there
- `ds-encryptor-1.0.0.jar` from the development team

The default settings request about 5.5 CPU cores and 18 GiB of memory in total.

## Deployment steps

### 1. Choose the namespace

AML Screening can run **in the SAS Viya namespace** or **in a separate namespace**. The same files work for both. Only these steps differ:

| Step | SAS Viya namespace | Separate namespace |
|---|---|---|
| 5. `AML_SCREENING_NAMESPACE` | The SAS Viya namespace | The new namespace. Create it first: this project does not |
| 5. `DATA_ACCESS_PVC_NAME` | The PVC SAS Studio already uses | A PVC you create in the new namespace (step 9) |
| 6. SAS Viya CA certificate | Read from the SAS secret | Add it to `configuration/tls-certificates/` |
| 7. TLS, if you turn it on | Use the SAS secret `sas-ingress-certificate` | Copy it into `aml-screening-ingress-certificate` |

Read [Same namespace or separate namespace](#same-namespace-or-separate-namespace) before you choose.

### 2. Build and push the Solr image

```sh
cd images/solr
docker build -t <registry>/<repository>/solr-server:<tag> .
docker push <registry>/<repository>/solr-server:<tag>
cd ../..
```

Use a new tag every time you change something in `images/solr/`.

### 3. Push the other images

The registry must contain these images, with exactly these names:

`name-screening`, `batch-screening`, `adhoc-notifier`, `disposition-feedback`, `online-notifier`, `offline-notifier`, `swift-gateway`, `swift-notifier`, `zookeeper-server`

### 4. Encrypt the passwords

The applications read encrypted passwords. Choose one secret key, then run this once for each of the AML database, SAS database and SAS user passwords:

```sh
java -jar ds-encryptor-1.0.0.jar encrypt '<password>' PBEWITHHMACSHA512ANDAES_256 '<secret key>'
```

### 5. Replace the placeholders

Placeholders are names in double curly braces. List the ones that are left:

```sh
grep -rnE '\{\{ [A-Z_]+ \}\}' --exclude-dir=.git --exclude-dir=docs .
```

| Placeholder | Value |
|---|---|
| `AML_SCREENING_NAMESPACE` | Namespace from step 1 |
| `INGRESS_HOSTNAME` | Public hostname of SAS Viya, without `https://` |
| `AML_SCREENING_HOSTNAME` | Only with the standalone Contour root proxy: its own hostname, without `https://` |
| `REGISTRY_HOSTNAME`, `REPOSITORY_PATH` | Where the images are |
| `AML_SCREENING_REGISTRY_USERNAME`, `AML_SCREENING_REGISTRY_PASSWORD` | Registry login |
| `*_IMAGE_TAG` | Tag of each image |
| `AML_DB_HOST`, `AML_DB_PORT`, `AML_DB_NAME`, `AML_DB_USERNAME` | AML database |
| `SAS_DB_HOST`, `SAS_DB_PORT`, `SAS_DB_NAME`, `SAS_DB_USERNAME` | SAS database |
| `AML_DB_PASSWORD`, `SAS_DB_PASSWORD` | **Plain** passwords, used by Solr |
| `AML_DB_ENC_PASSWORD`, `SAS_DB_ENC_PASSWORD`, `SAS_ENC_PASSWORD` | **Encrypted** passwords from step 4 |
| `DATASCIENCE_SECRET_KEY` | The secret key from step 4 |
| `SAS_CLIENT_ID` | SAS Logon client ID |
| `SAS_USERNAME` | SAS user that creates the alerts |
| `STATUS_CALLBACK_URL`, `STATUS_CALLBACK_COUNTERPARTY_CODE` | Where disposition feedback sends the decisions, and the code it sends with them |
| `DATA_ACCESS_PVC_NAME` | The shared volume (PVC) that SAS Studio uses |
| `RWO_STORAGE_CLASS_NAME`, `RWX_STORAGE_CLASS_NAME` | Storage classes |

Files in `examples/` that `kustomization.yaml` does not list are not used, so their placeholders can stay.

### 6. Add the trusted certificates

The services trust the standard public CAs, plus:

- the SAS Viya CA, read from the secret `sas-viya-ca-certificate-secret` **when it is in the same namespace**. Only its `ca.crt` is used: the CA private key in that secret is never mounted
- any certificate you add to `configuration/tls-certificates/`

**Which certificates to add:**

| Certificate | SAS Viya namespace | Separate namespace |
|---|---|---|
| CA of the SAS Viya hostname, generated by SAS | Not needed | Add it |
| CA of the SAS Viya hostname, provided by your company | Add it | Add it |
| CA of any other HTTPS server the services call, such as the disposition feedback callback URL | Add it if private | Add it if private |

If there is nothing to add, skip this step: the services start without extra certificates.

**To add certificates:**

1. Put the files in `configuration/tls-certificates/`, in PEM format. A file can hold several certificates. Never put private keys there.
2. List them in `configuration/tls-certificates/trusted-certificates.yaml`, replacing `files: []`:

   ```yaml
   files:
   - tls-certificates/sas-viya-ca.pem
   - tls-certificates/company-ca.pem
   ```

To get the CA that SAS generated, from the SAS Viya namespace:

```sh
kubectl -n <sas namespace> get secret sas-viya-ca-certificate-secret \
  -o jsonpath='{.data.ca\.crt}' | base64 -d > configuration/tls-certificates/sas-viya-ca.pem
```

Each pod logs which certificates it trusts: `kubectl -n <namespace> logs <pod> -c truststore`.

### 7. Choose how the services are published

In the root `kustomization.yaml`, keep **one** of these lines under `resources`:

| Cluster uses | Line |
|---|---|
| Contour (default) | `overlays/network/projectcontour.io/httpproxy` |
| NGINX Ingress | `overlays/network/networking.k8s.io/ingress` |
| OpenShift Route | `overlays/network/route.openshift.io/route` |

On OpenShift, also turn on the [OpenShift component](#openshift).

**Contour needs one more step.** The services are not reachable until a root proxy includes them. To publish them on the SAS Viya hostname:

1. Copy `examples/network/projectcontour.io/httpproxy/root-httpproxy-includes-transformer.yaml` into the `site-config` folder of your **SAS Viya** deployment.
2. Replace its two placeholders, `AML_SCREENING_NAMESPACE` and `SAS_VIYA_NAMESPACE`. In the SAS Viya namespace, both get the same value.
3. Add it under `transformers` in the **SAS Viya** `kustomization.yaml`.
4. Deploy AML Screening first (step 10), then build and apply SAS Viya again.

Do not edit the SAS root proxy by hand: the next SAS Viya update removes the change.

To use a separate hostname instead, add the standalone root proxy under `resources` in the root `kustomization.yaml`, and set `AML_SCREENING_HOSTNAME` (step 5):

```yaml
resources:
# ...
- examples/network/projectcontour.io/httpproxy/root-httpproxy.yaml
```

Never use it with the SAS Viya hostname: two root proxies with the same hostname conflict. It serves plain HTTP until you turn on [TLS](#tls).

For Ingress, also look at the class example in `examples/network/networking.k8s.io/ingress/`.

#### TLS

TLS is off by default, as in the old deployment. Contour included in the SAS root proxy is the exception: it always gets HTTPS from that proxy, with the SAS Viya certificate.

To turn TLS on, use the SAS Viya certificate, `sas-ingress-certificate`:

| | SAS Viya namespace | Separate namespace |
|---|---|---|
| Secret to use | `sas-ingress-certificate`, as it is | `aml-screening-ingress-certificate`, a copy made from files ([below](#copy-the-certificate-to-a-separate-namespace)) |
| SAS Viya renews its certificate | Nothing to do | Copy the files again, then build and apply |

Then turn it on for your network option:

| Network option | What to do |
|---|---|
| Contour, included in the SAS root proxy | Nothing |
| Contour, standalone root proxy | In `examples/network/projectcontour.io/httpproxy/root-httpproxy.yaml`, uncomment `tls` and set the secret |
| NGINX Ingress | Add `examples/network/networking.k8s.io/ingress/ingress-tls-transformer.yaml` under `transformers`. In a separate namespace, change the secret in it |
| OpenShift Route, with the cert-utils operator | Add `examples/network/route.openshift.io/route/route-tls-cert-utils-transformer.yaml` under `transformers`. In a separate namespace, change the secret in it |
| OpenShift Route, without the operator | See [Routes without cert-utils](#routes-without-cert-utils) |

With TLS on, plain HTTP requests are redirected to HTTPS. The standalone root proxy usually has its own hostname, so its certificate must cover that name: use the SAS Viya certificate only if it does, or put another certificate's files in the folder below.

##### Copy the certificate to a separate namespace

1. Copy the files from the SAS Viya secret into `configuration/tls-certificates/ingress/`:

   ```sh
   mkdir -p configuration/tls-certificates/ingress
   for key in tls.crt tls.key ca.crt; do
     kubectl -n <sas namespace> get secret sas-ingress-certificate -o go-template="{{index .data \"$key\" | base64decode}}" \
       > configuration/tls-certificates/ingress/$key
   done
   ```

2. Add the generator to the root `kustomization.yaml`. It creates the secret `aml-screening-ingress-certificate`:

   ```yaml
   generators:
   - examples/network/ingress-certificate-generator.yaml
   ```

**Never commit `tls.key`.** `.git/info/exclude` keeps `*.key` files out of Git.

##### Routes without cert-utils

A Route cannot point to a secret without the cert-utils operator, so the certificate is written into each Route during the build. This works on any OpenShift version and in both namespace options.

1. Copy the files into `configuration/tls-certificates/ingress/`, as in step 1 [above](#copy-the-certificate-to-a-separate-namespace). Do this in the SAS Viya namespace too.
2. Add to the root `kustomization.yaml`:

   ```yaml
   generators:
   - examples/network/route.openshift.io/route/route-tls-certificate-files-generator.yaml

   transformers:
   - examples/network/route.openshift.io/route/route-tls-certificate-files-transformer.yaml
   # ... the transformers already there
   ```

The private key ends up in every Route and in `site.yaml`, so anyone who can read Routes can read it. When SAS Viya renews its certificate, copy the files again, then build and apply.

##### Check

After you build and apply (step 10):

```sh
# Contour standalone: the TLS SECRET column shows the secret
kubectl -n <namespace> get httpproxy aml-screening-httpproxy-root
# Ingress: PORTS 80, 443
kubectl -n <namespace> get ingress -l app.kubernetes.io/part-of=aml-screening
# Route: TERMINATION edge/Redirect
kubectl -n <namespace> get route -l app.kubernetes.io/part-of=aml-screening
```

### 8. SWIFT

**If you use SWIFT**, turn on its shared storage by adding this to the root `kustomization.yaml`:

```yaml
components:
- overlays/storage/swift-watch-directory
```

**If you do not use SWIFT**, turn the two services off:

```yaml
replicas:
- name: aml-screening-swift-gateway
  count: 0
- name: aml-screening-swift-notifier
  count: 0
```

### 9. Prepare the log folder

The import job mounts the PVC named in `DATA_ACCESS_PVC_NAME`, which must be in the AML Screening namespace.

- **SAS Viya namespace:** use the PVC SAS Studio already uses.
- **Separate namespace:** a PVC cannot be shared between namespaces. Create one in the new namespace that points to the **same storage**, for example a PersistentVolume for the same NFS share. A new empty volume would work, but the logs would not be visible in SAS Studio.

The import job writes to `aml-screening/solr-import` on that volume, as user 8983. Make sure that user can create this folder, or create it and give the user write access. If it cannot write, the import still runs and logs only to the pod output.

### 10. Build and deploy

```sh
kustomize build . -o site.yaml
grep -nE '\{\{ [A-Z_]+ \}\}' site.yaml    # must print nothing
kubectl apply -f site.yaml
```

`site.yaml` contains passwords. Do not share or commit it.

### 11. Check the deployment

```sh
kubectl -n <namespace> get pods -l app.kubernetes.io/part-of=aml-screening
kubectl -n <namespace> logs job/aml-screening-solr-initialization
```

All pods must be `Running`, and the log must end with `Solr initialization completed`. The finished job is deleted after one hour.

### 12. Load Solr for the first time

The collections start empty. Load these six, **one at a time**:

`entity`, `Individual_entity`, `org_entity`, `entity_identifier`, `party-dim`, `High_Risk_Country`

Start a load:

```sh
kubectl -n <namespace> exec aml-screening-solr-server-0 -- \
  curl -sS "http://localhost:8983/solr/<collection>/dataimport?command=full-import&commit=true&clean=true"
```

Check it, and wait for the status `idle` before you start the next one:

```sh
kubectl -n <namespace> exec aml-screening-solr-server-0 -- \
  curl -sS "http://localhost:8983/solr/<collection>/dataimport?command=status"
```

Then run the daily import once by hand. It also fills the two `delta-` collections:

```sh
kubectl -n <namespace> create job solr-import-manual --from=cronjob/aml-screening-solr-import
kubectl -n <namespace> logs -f job/solr-import-manual
```

Every collection must show `SUCCESS`, except `High_Risk_Country`, which shows `NO_QUERY`. This is a known problem: it is only loaded by the full import above, so repeat that when its data changes.

## Same namespace or separate namespace

Both work, and nothing in this project conflicts with SAS Viya: the names, labels and public paths are all different, and SAS Viya updates do not remove or change these services.

**In both cases:**

- **Keep the two deployments separate.** Build and apply each one from its own folder. Do not add this project to the `resources` of the SAS Viya `kustomization.yaml`.
- **The services reach SAS Viya through its public hostname**, so they work from any namespace.
- **Check the node taints.** The pods only tolerate the taint `workload.sas.com/class=aml-screening`. If your nodes have others, such as a market or environment taint, see [Tolerating another node taint](#tolerating-another-node-taint).
- **Stopping SAS Viya does not stop AML Screening.** The SAS stop and start jobs ignore these services.
- **On OpenShift**, turn on the OpenShift component. See [OpenShift](#openshift).

| | SAS Viya namespace | Separate namespace |
|---|---|---|
| Setup | Less: the CA, the data volume and the TLS certificate are already there | Create the namespace and the data PVC, add the CA, and copy the TLS certificate if you turn TLS on |
| SAS Viya renews its hostname certificate | Nothing to do, except for Routes without cert-utils: copy the files again, then build and apply | With TLS on: copy the files again, then build and apply |
| Quotas and security rules | Shared with SAS Viya: check there is room | Its own |
| SAS Viya CA renewed | Restart the AML Screening pods to trust the new one | Replace the file, then build and apply |
| Deleting the namespace | Deletes both, including the Solr data | Deletes only AML Screening |

## Tolerating another node taint

By default the pods only tolerate the taint `workload.sas.com/class=aml-screening`. To let every workload also run on nodes with another taint:

1. In `examples/scheduling/toleration-transformer.yaml`, replace `TOLERATION_KEY` and `TOLERATION_VALUE` with the key and value of the taint. It is written for the `NoSchedule` effect; change `effect` if the taint uses another one.
2. Add the file under `transformers` in the root `kustomization.yaml`:

   ```yaml
   transformers:
   - examples/scheduling/toleration-transformer.yaml
   ```

For a second taint, copy the file, give its three transformers new `metadata.name` values, and add the copy too.

## OpenShift

OpenShift controls which user IDs a pod can use with security context constraints (SCC). The default one, `restricted-v2`, allows only random IDs, but Solr, ZooKeeper and the Solr import need fixed ones. The OpenShift component runs those three with `nonroot-v2`, which is included in OpenShift and never allows root.

Add it to the root `kustomization.yaml`. If `components` is already there, for example for the SWIFT shared storage, add the line to the same list:

```yaml
components:
- overlays/openshift
```

| Workload | Change |
|---|---|
| Solr, Solr import | Run as user 8983, with the service account `aml-screening-solr` |
| ZooKeeper | Runs as user 1000, with the same service account |
| Batch screening | Writable `reports` and `retry-input` folders. They are emptied when the pod is replaced |

**A cluster administrator must approve this once per namespace.** The component contains the RoleBinding `aml-screening-solr-nonroot-v2`, which usually only an administrator can create. If you are not one, ask an administrator to apply [overlays/openshift/role-binding.yaml](overlays/openshift/role-binding.yaml), with its placeholder replaced, before you deploy:

```sh
kubectl -n <namespace> apply -f overlays/openshift/role-binding.yaml
```

After you build and apply (step 10), check that the pods use it. The output must be `nonroot-v2`:

```sh
kubectl -n <namespace> get pod aml-screening-solr-server-0 aml-screening-zookeeper-server-0 \
  -o jsonpath='{range .items[*]}{.metadata.annotations.openshift\.io/scc}{"\n"}{end}'
```

If these pods are not created, the RoleBinding is missing: `kubectl -n <namespace> describe statefulset aml-screening-solr-server` shows the reason.

The other services run as a random user and are not changed. Name screening and disposition feedback were checked: any user can write to their log folder. Check the logs of the notifiers and the SWIFT gateway for `Permission denied` after the first deployment.

## Updating

Change the files, then build and apply again:

```sh
kubectl -n <namespace> delete job aml-screening-solr-initialization --ignore-not-found
kustomize build . -o site.yaml
kubectl apply -f site.yaml
```

Delete the job first, because Kubernetes cannot change an existing job. It is safe to run again and keeps the Solr data.

If a collection is ever deleted and created again, repeat its full load from step 12.

## Troubleshooting

| Problem | Check |
|---|---|
| Pod is `Pending` | Storage class, PVC name, node taints, free CPU and memory: `kubectl describe pod` |
| Pod is `ImagePullBackOff` | Image name, tag and registry login |
| Pod stops at `Init` | A file in `configuration/tls-certificates/` holds an invalid certificate: `kubectl logs <pod> -c truststore`, then step 6 |
| Application cannot log in to SAS or reach it | The hostname resolves inside the cluster, the trusted certificates (step 6), the SAS user and its encrypted password |
| Public path returns 404 | Contour: the root proxy includes are missing (step 7) |
| Screening finds nothing | Solr is empty: do step 12 |
| Daily import fails | Pod output of the import job, then the Solr server log |

## Security note

Solr is public at `/solr` **without a login**. Restrict access to that path, or remove `aml-screening-solr-server.yaml` from the network overlay you use. The services reach Solr inside the cluster and do not need the public path.
