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
| `overlays/` | Public access, Java truststore, SWIFT storage |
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
| 7. TLS certificate for Ingress or Route | Already there | Copy it from the SAS Viya namespace |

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

**Contour needs one more step.** The services are not reachable until a root proxy includes them. To publish them on the SAS Viya hostname:

1. Copy `examples/network/projectcontour.io/httpproxy/root-httpproxy-includes-transformer.yaml` into the `site-config` folder of your **SAS Viya** deployment.
2. Replace its two placeholders, `AML_SCREENING_NAMESPACE` and `SAS_VIYA_NAMESPACE`. In the SAS Viya namespace, both get the same value.
3. Add it under `transformers` in the **SAS Viya** `kustomization.yaml`.
4. Deploy AML Screening first (step 10), then build and apply SAS Viya again.

Do not edit the SAS root proxy by hand: the next SAS Viya update removes the change.

To use a separate hostname instead, use `root-httpproxy.yaml` from the same folder. Never use it with the SAS Viya hostname: two root proxies with the same hostname conflict.

For Ingress, also look at the class example in `examples/network/networking.k8s.io/ingress/`.

#### TLS certificate

The services are published on the SAS Viya hostname, so they use its certificate: the secret `sas-ingress-certificate` in the SAS Viya namespace.

| Cluster uses | What to do |
|---|---|
| Contour, included in the SAS root proxy | Nothing: the SAS root proxy serves the certificate, in both namespace options |
| NGINX Ingress | [Ingress TLS](#ingress-tls) |
| OpenShift Route | [Route TLS](#route-tls): choose one of three options |

With the standalone `root-httpproxy.yaml` on its own hostname, use a certificate for that hostname instead.

##### Copy the secret to a separate namespace

Ingress TLS and Route options A and B read the secret `sas-ingress-certificate` from the AML Screening namespace. In a **separate namespace**, copy it there first. Run this in `bash`; it copies the certificate and key without writing them to disk:

```sh
SAS_NS=<sas namespace>
AML_NS=<aml screening namespace>
kubectl -n "$AML_NS" create secret tls sas-ingress-certificate \
  --cert=<(kubectl -n "$SAS_NS" get secret sas-ingress-certificate -o jsonpath='{.data.tls\.crt}' | base64 -d) \
  --key=<(kubectl -n "$SAS_NS" get secret sas-ingress-certificate -o jsonpath='{.data.tls\.key}' | base64 -d) \
  --dry-run=client -o yaml | kubectl apply -f -
```

The copy does not follow the original: **run it again whenever SAS Viya renews its certificate**. To see when it expires:

```sh
kubectl -n "$SAS_NS" get secret sas-ingress-certificate -o jsonpath='{.data.tls\.crt}' \
  | base64 -d | openssl x509 -noout -enddate
```

The copy contains the private key, so treat it like the original: limit who can read Secrets in the AML Screening namespace.

##### Ingress TLS

1. In a separate namespace, [copy the secret](#copy-the-secret-to-a-separate-namespace).
2. Add the file under the existing `transformers` list in the root `kustomization.yaml`:

   ```yaml
   transformers:
   - examples/network/networking.k8s.io/ingress/ingress-tls-transformer.yaml
   ```

3. Build and apply (step 10). The `PORTS` column must show `80, 443`:

   ```sh
   kubectl -n <namespace> get ingress -l app.kubernetes.io/part-of=aml-screening
   ```

##### Route TLS

Choose the option that matches your OpenShift cluster:

| Option | Use when | Private key stays in the Secret | Follows SAS certificate renewals |
|---|---|---|---|
| A. cert-utils operator | The operator is installed, as SAS Viya on OpenShift usually requires | Yes | Yes, in the SAS Viya namespace |
| B. Secret reference | OpenShift 4.19 or later, without the operator | Yes | Yes, in the SAS Viya namespace |
| C. Certificate files | Any OpenShift version, without the operator | **No**: it is copied into every Route | No: rebuild and apply |

In a separate namespace, options A and B need a [copy of the secret](#copy-the-secret-to-a-separate-namespace), which you renew by hand. Option C works the same in both namespace options.

**Option A: cert-utils operator.** The operator copies the secret into the routes. In a separate namespace, copy the secret first. Then add to `transformers` in the root `kustomization.yaml`:

```yaml
transformers:
- examples/network/route.openshift.io/route/route-tls-cert-utils-transformer.yaml
```

**Option B: Secret reference.** Each route points to the secret with `externalCertificate`, and the router reads it directly. The option also creates a Role that lets the OpenShift router read only that secret. In OpenShift 4.16 to 4.18 this needs the `RouteExternalCertificate` feature gate. In a separate namespace, copy the secret first. Then add to the root `kustomization.yaml`:

```yaml
components:
- examples/network/route.openshift.io/route/route-tls-external-certificate
```

**Option C: Certificate files.** The certificate and key are written into every route during the build, as in the SAS Viya `openshift-no-cert-utils-operator` overlay. You can reuse the files prepared for SAS Viya.

1. Put three PEM files in `configuration/tls-certificates/route/`:
   - `tls.crt`: the certificate of the SAS Viya hostname, followed by its intermediate CAs
   - `tls.key`: its private key
   - `ca.crt`: the CA chain

   To take them from the SAS Viya secret:

   ```sh
   mkdir -p configuration/tls-certificates/route
   for key in tls.crt tls.key ca.crt; do
     kubectl -n <sas namespace> get secret sas-ingress-certificate -o go-template="{{index .data \"$key\" | base64decode}}" \
       > configuration/tls-certificates/route/$key
   done
   ```

2. Add the two files to the root `kustomization.yaml`:

   ```yaml
   generators:
   - examples/network/route.openshift.io/route/route-tls-certificate-files-generator.yaml

   transformers:
   - examples/network/route.openshift.io/route/route-tls-certificate-files-transformer.yaml
   ```

The key ends up in every Route and in `site.yaml`, so anyone who can read routes can read it. **Never commit `tls.key`**, and build and apply again whenever the certificate is renewed.

**Check the routes** after you build and apply (step 10):

```sh
# Options A and C: prints the start of the certificate
kubectl -n <namespace> get route aml-screening-name-screening -o jsonpath='{.spec.tls.certificate}' | head -c 64

# Option B: prints the secret name and the route status
kubectl -n <namespace> get route aml-screening-name-screening \
  -o jsonpath='{.spec.tls.externalCertificate.name} {.status.ingress[0].conditions[0].status}'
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
- **On OpenShift**, Solr and ZooKeeper use the fixed group IDs 8983 and 1000, which the default security constraint does not allow.

| | SAS Viya namespace | Separate namespace |
|---|---|---|
| Setup | Less: the CA, the data volume and the TLS certificate are already there | Create the namespace and the data PVC, add the CA, and copy the TLS certificate for Ingress or Route |
| SAS Viya renews its hostname certificate | Nothing to do, except for Route option C: build and apply again | Copy it again for Ingress and Route options A and B; build and apply again for Route option C |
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
