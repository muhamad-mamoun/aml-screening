# AML Screening Deployment Guide

This guide explains how to deploy and maintain AML Screening on Kubernetes or OpenShift, next to SAS Viya. For a description of the services and the project files, see [README.md](README.md).

## Contents

- [Prerequisites](#prerequisites)
- [Choose your options](#choose-your-options)
- [Deployment](#deployment)
  - [Step 1: Prepare your copy](#step-1-prepare-your-copy)
  - [Step 2: Push the images](#step-2-push-the-images)
  - [Step 3: Encrypt the passwords](#step-3-encrypt-the-passwords)
  - [Step 4: Replace the placeholders](#step-4-replace-the-placeholders)
  - [Step 5: Set up the namespace](#step-5-set-up-the-namespace)
  - [Step 6: Add trusted certificates](#step-6-add-trusted-certificates)
  - [Step 7: Publish the services](#step-7-publish-the-services)
  - [Step 8: Turn on TLS](#step-8-turn-on-tls)
  - [Step 9: Set the remaining options](#step-9-set-the-remaining-options)
  - [Step 10: Build and deploy](#step-10-build-and-deploy)
  - [Step 11: Connect to the SAS root proxy](#step-11-connect-to-the-sas-root-proxy)
  - [Step 12: Verify the deployment](#step-12-verify-the-deployment)
  - [Step 13: Load the Solr data](#step-13-load-the-solr-data)
- [Maintenance](#maintenance)
  - [Apply a change](#apply-a-change)
  - [Remove a service](#remove-a-service)
  - [Renew certificates](#renew-certificates)
- [Security](#security)
- [Troubleshooting](#troubleshooting)

## Prerequisites

**Tools**

- `kubectl`, with access to the cluster
- `kustomize` (this project is tested with v5.8.0)
- `docker` or `podman`
- Java 21 and `ds-encryptor-1.0.0.jar` from the development team, to encrypt the passwords

**Environment**

- A running SAS Viya, whose public hostname resolves **from inside the cluster**
- The AML and SAS PostgreSQL databases, reachable from the cluster
- An image registry that the cluster can pull from
- A `ReadWriteOnce` (RWO) storage class, for 20 GiB of Solr data and 10 GiB of ZooKeeper data
- About 5.5 CPU cores and 18 GiB of memory free for the pods

**Only for some options**

| Option | Also needed |
|---|---|
| SWIFT | A `ReadWriteMany` (RWX) storage class |
| OpenShift | A cluster administrator, to approve one permission |
| OpenShift Routes in a separate namespace | A cluster administrator, to allow one hostname in two namespaces |

## Choose your options

Make these decisions first. Each step tells you what to do for your choice.

| Decision | Choices | Step |
|---|---|---|
| Where do you deploy? | **SAS Viya namespace** (default), or a separate namespace | [5](#step-5-set-up-the-namespace) |
| Are there extra CA certificates to trust? | **No** (default), or yes. A separate namespace normally needs the SAS Viya CA | [6](#step-6-add-trusted-certificates) |
| How are the services published? | **Contour on the SAS Viya hostname** (default), Contour on its own hostname, NGINX Ingress, or OpenShift Route | [7](#step-7-publish-the-services) |
| Do you need TLS? | **Off** (default), or on. Contour on the SAS Viya hostname always uses the HTTPS of SAS Viya | [8](#step-8-turn-on-tls) |
| Which services do you need? | **All** (default), or leave out the optional ones | [9](#services) |
| Do you use SWIFT? | Yes or no. **Both need a change** | [9](#swift) |
| Is the cluster OpenShift? | **No** (default), or yes | [9](#openshift) |
| Do your nodes have other taints? | **No** (default), or yes | [9](#node-taints) |

**Which namespace to choose**

| | SAS Viya namespace | Separate namespace |
|---|---|---|
| Setup | Simplest: uses the SAS Viya CA, certificate and data volume directly | Needs the steps marked *separate namespace* |
| Daily import logs | Saved as files that SAS Studio can open | In the pod output only |
| CPU, memory and quotas | Shared with SAS Viya | Separate quota |
| Deleting the namespace | Deletes SAS Viya and AML Screening | Deletes only AML Screening |

In both cases, the resource names and public paths do not conflict with SAS Viya. Keep the two deployments separate: do not add this project to the `resources` of the SAS Viya `kustomization.yaml`.

## Deployment

In the commands, replace `<namespace>` with the AML Screening namespace and `<sas-namespace>` with the SAS Viya namespace. Run every command from the project folder.

**How to edit the root `kustomization.yaml`:** this is the `kustomization.yaml` in the project folder, which selects what is deployed. Several steps add lines under a key, such as `transformers` or `components`. Each key can appear only once. If the key is already there, add your line to its list and keep the existing lines. If it is not, add the key at the end of the file.

### Step 1: Prepare your copy

This project is a template. Make a private copy for each environment and edit only the copy.

If the copy is a Git repository, keep the generated manifest and the private keys out of it. This setting is local, so repeat it in every clone:

```sh
printf '%s\n' '/site.yaml' '*.key' >> .git/info/exclude
```

> **Warning:** After step 4, `configuration/config.secret.properties` and `configuration/docker.config.json` contain real passwords. Never commit them to the template or to a shared repository.

### Step 2: Push the images

1. Build and push the Solr image:

   ```sh
   docker build -t <registry>/<repository>/solr-server:<tag> images/solr
   docker push <registry>/<repository>/solr-server:<tag>
   ```

2. Push the images of the other services you deploy to the same repository, with exactly these names:

   - `name-screening`
   - `batch-screening`
   - `adhoc-notifier`
   - `disposition-feedback`
   - `online-notifier`
   - `offline-notifier`
   - `swift-gateway`
   - `swift-notifier`
   - `zookeeper-server`

Use a new tag each time you change an image. Nodes can keep using the old image if the tag stays the same.

### Step 3: Encrypt the passwords

1. Choose one secret key. Use the same key for all three passwords.
2. Run this command once for each password: the AML database, the SAS database and the SAS user.

   ```sh
   java -jar ds-encryptor-1.0.0.jar encrypt '<password>' PBEWITHHMACSHA512ANDAES_256 '<secret key>'
   ```

3. Keep the secret key and the three results for step 4.

### Step 4: Replace the placeholders

Placeholders look like `{{ NAME }}`. Set the values in these files:

| File | What to set |
|---|---|
| `kustomization.yaml` | `AML_SCREENING_NAMESPACE`: the namespace to deploy AML Screening in |
| `configuration/config.properties` | The values that the services read |
| `configuration/config.secret.properties` | The passwords of the databases and the SAS user |
| `configuration/docker.config.json` | The login of the image registry |
| Files in `examples/` | The images, the storage, and the options you use |

In the two properties files, write the values as they are, without quotes. In the other files, keep the double quotes.

#### 4.1 Values

Set these in `configuration/config.properties`:

| Name | Value |
|---|---|
| `SAS_VIYA_HOSTNAME` | Public hostname of SAS Viya, without `https://` |
| `SAS_USERNAME` | SAS user that creates the alerts |
| `AML_DB_HOSTNAME`, `AML_DB_PORT`, `AML_DB_NAME`, `AML_DB_USERNAME` | AML database |
| `SAS_DB_HOSTNAME`, `SAS_DB_PORT`, `SAS_DB_NAME`, `SAS_DB_USERNAME` | SAS database |
| `DISPOSITION_CALLBACK_URL` | URL that receives the alert decisions |
| `DISPOSITION_CALLBACK_COUNTERPARTY_CODE` | Counterparty code sent with each decision |

> **Note:** `SAS_VIYA_HOSTNAME` is always the SAS Viya hostname, because the services call SAS Viya on it. If you publish the services on a separate hostname with Contour, you also set `AML_SCREENING_HOSTNAME` in step 7.

#### 4.2 Passwords

Set these in `configuration/config.secret.properties`:

| Name | Value |
|---|---|
| `AML_DB_PASSWORD`, `SAS_DB_PASSWORD` | Database passwords in **plain text**, for Solr |
| `AML_DB_ENCRYPTED_PASSWORD`, `SAS_DB_ENCRYPTED_PASSWORD` | The same passwords, **encrypted** in step 3 |
| `SAS_ENCRYPTED_PASSWORD` | Password of the SAS user that creates the alerts, **encrypted** in step 3 |
| `PASSWORD_ENCRYPTION_KEY` | Secret key from step 3 |

#### 4.3 Registry login

Set these in `configuration/docker.config.json`:

| Name | Value |
|---|---|
| `IMAGE_REGISTRY_HOSTNAME` | Hostname of the image registry |
| `IMAGE_REGISTRY_USERNAME`, `IMAGE_REGISTRY_PASSWORD` | Registry login. If the password contains `"` or `\`, write a `\` before it |

#### 4.4 Images and storage

The root `kustomization.yaml` already uses these files:

| File | Placeholder | Value |
|---|---|---|
| `examples/registry/mirror.yaml` | `IMAGE_REGISTRY_HOSTNAME` | The same registry hostname as in 4.3 |
| | `IMAGE_REPOSITORY_PATH` | Path of the images in the registry |
| | `*_IMAGE_TAG` | Tag of each image |
| `examples/storage/rwo-storageclass-transformer.yaml` | `RWO_STORAGE_CLASS_NAME` | RWO storage class. To use the default storage class of the cluster, remove this file from `kustomization.yaml` instead |
| `examples/storage/rwx-storageclass-transformer.yaml` | `RWX_STORAGE_CLASS_NAME` | RWX storage class. Only if you use SWIFT |
| `examples/storage/solr-import-data-pvc-transformer.yaml` | `SAS_DATA_PVC_NAME` | Name of the data PVC that SAS Studio uses. Only in the SAS Viya namespace |

The registry hostname and path are the same for every image. To set them all at once:

```sh
sed -i 's|{{ IMAGE_REGISTRY_HOSTNAME }}|<registry>|; s|{{ IMAGE_REPOSITORY_PATH }}|<repository>|' examples/registry/mirror.yaml
```

Later steps tell you when to use the other files in `examples/`. Leave the placeholders in the files you do not use. Step 10 checks that none reach the cluster.

In the files in `base/` and in `configuration/common-config.yaml`, leave values such as `${SAS_VIYA_HOSTNAME}` as they are. Each service fills them in when it starts.

### Step 5: Set up the namespace

#### SAS Viya namespace

The daily import saves its logs in `aml-screening/solr-import` on the SAS data volume. It runs as user ID 8983.

Make sure this user can create that folder. If not, create the folder and give user 8983 write access. Without access, the import still runs, but its logs are only in the pod output.

#### Separate namespace

1. Create the namespace:

   ```sh
   kubectl create namespace <namespace>
   ```

2. Remove the SAS data volume from the daily import. A pod cannot use a volume claim from another namespace, so the import would never start. Under `transformers` in the root `kustomization.yaml`, replace `examples/storage/solr-import-data-pvc-transformer.yaml` with:

   ```yaml
   transformers:
   - examples/storage/solr-import-remove-data-pvc-transformer.yaml
   ```

The import now logs only to the pod output. Its log starts with a `WARN` line, `Cannot write the log file ...`, which is expected. Kubernetes keeps the last 3 successful and the last 3 failed runs.

### Step 6: Add trusted certificates

The services already trust the public CAs. Use this table to see which others to add:

| CA certificate | SAS Viya namespace | Separate namespace |
|---|---|---|
| SAS Viya hostname, CA generated by SAS Viya | Nothing to do: read automatically | Add it |
| SAS Viya hostname, private CA of your company | Add it | Add it |
| Private CA of another HTTPS server, such as the one in `DISPOSITION_CALLBACK_URL` | Add it | Add it |

If there is nothing to add, go to step 7. Otherwise:

1. Copy the CA certificates to `configuration/tls-certificates/`, in PEM format. Do not put private keys in these files.

   To get the CA that SAS Viya generated:

   ```sh
   kubectl -n <sas-namespace> get secret sas-viya-ca-certificate-secret \
     -o jsonpath='{.data.ca\.crt}' | base64 -d > configuration/tls-certificates/sas-viya-ca.pem
   ```

2. In `configuration/tls-certificates/trusted-certificates.yaml`, replace `files: []` with the list of your files. For example:

   ```yaml
   files:
   - tls-certificates/sas-viya-ca.pem
   - tls-certificates/company-ca.pem
   ```

### Step 7: Publish the services

Follow **one** of these sections. The root `kustomization.yaml` must contain exactly one `overlays/network/` line, under `resources`.

If your cluster has more than one ingress controller, also set the class: replace `INGRESS_CLASS_NAME` in the file for your controller, then add the file under `transformers`.

| Controller | File |
|---|---|
| Contour | `examples/network/projectcontour.io/httpproxy/httpproxy-class-transformer.yaml` |
| NGINX Ingress | `examples/network/networking.k8s.io/ingress/ingress-class-transformer.yaml` |

#### Contour on the SAS Viya hostname

This is the default, so change nothing now. After you deploy, [step 11](#step-11-connect-to-the-sas-root-proxy) connects the services to the SAS Viya proxy.

#### Contour on its own hostname

Keep the default network line, and add the AML Screening root proxy:

```yaml
resources:
- examples/network/projectcontour.io/httpproxy/root-httpproxy.yaml
```

In `examples/network/projectcontour.io/httpproxy/root-httpproxy.yaml`, replace `AML_SCREENING_HOSTNAME` with the new hostname, without `https://`. Keep `SAS_VIYA_HOSTNAME` from step 4: the services still need it to call SAS Viya.

> **Warning:** Do not use the SAS Viya hostname here. Contour does not accept two root proxies with the same hostname.

#### NGINX Ingress

Under `resources`, replace `overlays/network/projectcontour.io/httpproxy` with the Ingress line, and add the hostname file under `transformers`:

```yaml
resources:
- overlays/network/networking.k8s.io/ingress

transformers:
- overlays/network/networking.k8s.io/ingress/hostname-transformer.yaml
```

#### OpenShift Route

1. Under `resources`, replace `overlays/network/projectcontour.io/httpproxy` with the Route line, and add the hostname file under `transformers`:

   ```yaml
   resources:
   - overlays/network/route.openshift.io/route

   transformers:
   - overlays/network/route.openshift.io/route/hostname-transformer.yaml
   ```

2. **Separate namespace only:** OpenShift by default rejects Routes that use a hostname from another namespace, and these Routes use the SAS Viya hostname. Ask a cluster administrator to allow it. This setting affects every namespace in the cluster:

   ```sh
   oc -n openshift-ingress-operator patch ingresscontroller/default --type=merge \
     -p '{"spec":{"routeAdmission":{"namespaceOwnership":"InterNamespaceAllowed"}}}'
   ```

### Step 8: Turn on TLS

**Skip this step** if you do not need TLS, or if you use Contour on the SAS Viya hostname.

#### 8.1 Find your certificate

| Your setup | Certificate to use | Next |
|---|---|---|
| OpenShift Route, without the cert-utils operator | Files, written into each Route | [8.2](#82-prepare-the-certificate-files), then [8.4](#84-turn-tls-on) |
| SAS Viya namespace, and the SAS Viya certificate covers your hostname | Secret `sas-ingress-certificate`, which already exists | [8.4](#84-turn-tls-on) |
| Any other setup | Secret `aml-screening-ingress-certificate`, which you create | [8.2](#82-prepare-the-certificate-files), [8.3](#83-create-the-secret), then [8.4](#84-turn-tls-on) |

NGINX Ingress and OpenShift Routes use the SAS Viya hostname, so the SAS Viya certificate covers them. Contour on its own hostname needs a certificate that includes that hostname.

#### 8.2 Prepare the certificate files

Put these PEM files in `configuration/tls-certificates/ingress/`:

| File | Content |
|---|---|
| `tls.crt` | Certificate of the hostname, followed by any intermediate CAs |
| `tls.key` | Private key of the certificate |
| `ca.crt` | CA chain |

To copy them from SAS Viya:

```sh
mkdir -p configuration/tls-certificates/ingress
for key in tls.crt tls.key ca.crt; do
  kubectl -n <sas-namespace> get secret sas-ingress-certificate \
    -o go-template="{{index .data \"$key\" | base64decode}}" \
    > configuration/tls-certificates/ingress/$key
done
```

> **Warning:** `tls.key` is a private key. Never commit or share it.

#### 8.3 Create the secret

1. In `examples/network/ingress-certificate-generator.yaml`, set the path of each file:

   ```yaml
   files:
   - tls.crt=configuration/tls-certificates/ingress/tls.crt
   - tls.key=configuration/tls-certificates/ingress/tls.key
   - ca.crt=configuration/tls-certificates/ingress/ca.crt
   ```

2. Add the file to the root `kustomization.yaml`. The build then creates the secret `aml-screening-ingress-certificate`:

   ```yaml
   generators:
   - examples/network/ingress-certificate-generator.yaml
   ```

#### 8.4 Turn TLS on

Follow the section for your network option. The files name the secret `sas-ingress-certificate`. If you created your own secret in 8.3, change the name to `aml-screening-ingress-certificate`.

**Contour on its own hostname:** in `examples/network/projectcontour.io/httpproxy/root-httpproxy.yaml`, remove the `#` from these two lines:

```yaml
    tls:
      secretName: sas-ingress-certificate
```

**NGINX Ingress:** in `examples/network/networking.k8s.io/ingress/ingress-tls-transformer.yaml`, replace `SAS_VIYA_HOSTNAME` with the hostname from step 4. Then add the file to the root `kustomization.yaml`:

```yaml
transformers:
- examples/network/networking.k8s.io/ingress/ingress-tls-transformer.yaml
```

**OpenShift Route, with the cert-utils operator:** add to the root `kustomization.yaml`:

```yaml
transformers:
- examples/network/route.openshift.io/route/route-tls-cert-utils-transformer.yaml
```

**OpenShift Route, without the cert-utils operator:**

1. In `examples/network/route.openshift.io/route/route-tls-certificate-files-generator.yaml`, set the path of each file:

   ```yaml
   files:
   - certificate=configuration/tls-certificates/ingress/tls.crt
   - key=configuration/tls-certificates/ingress/tls.key
   - caCertificate=configuration/tls-certificates/ingress/ca.crt
   ```

2. Add to the root `kustomization.yaml`:

   ```yaml
   generators:
   - examples/network/route.openshift.io/route/route-tls-certificate-files-generator.yaml

   transformers:
   - examples/network/route.openshift.io/route/route-tls-certificate-files-transformer.yaml
   ```

### Step 9: Set the remaining options

#### Services

**Skip this section** if you need all the services.

You can leave out these services:

| Service | Has a public path |
|---|---|
| `aml-screening-adhoc-notifier` | Yes |
| `aml-screening-disposition-feedback` | Yes |
| `aml-screening-online-notifier` | No |
| `aml-screening-offline-notifier` | No |
| `aml-screening-swift-gateway` | No |
| `aml-screening-swift-notifier` | No |

The others are always required.

1. Under `resources` in the root `kustomization.yaml`, comment out each service you do not need. For example:

   ```yaml
   # - base/aml-screening-adhoc-notifier
   ```

2. **Only for a service with a public path:** comment out its file in the `kustomization.yaml` of your network overlay, in `overlays/network/`:

   ```yaml
   # - aml-screening-adhoc-notifier.yaml
   ```

   With Contour, also remove its entry from the root proxy file you use: `root-httpproxy-includes-transformer.yaml` ([step 11](#step-11-connect-to-the-sas-root-proxy)) or `root-httpproxy.yaml` ([step 7](#contour-on-its-own-hostname)).

3. If you leave out `aml-screening-disposition-feedback`, leave `DISPOSITION_CALLBACK_URL` and `DISPOSITION_CALLBACK_COUNTERPARTY_CODE` empty in `configuration/config.properties`.

To leave out a service that is already deployed, see [Remove a service](#remove-a-service).

#### SWIFT

**If you use SWIFT**, replace `RWX_STORAGE_CLASS_NAME` in `examples/storage/rwx-storageclass-transformer.yaml`, then add the shared storage to the root `kustomization.yaml`:

```yaml
components:
- overlays/storage/swift-watch-directory
```

**If you do not use SWIFT**, comment out its two services in the root `kustomization.yaml`:

```yaml
# - base/aml-screening-swift-notifier
# - base/aml-screening-swift-gateway
```

#### OpenShift

**Skip this section** if the cluster is not OpenShift.

Solr, ZooKeeper and the daily import need fixed user IDs, which OpenShift does not allow by default. Add this component to the root `kustomization.yaml`. It runs them with `nonroot-v2`, a permission set that is included in OpenShift and does not allow root:

```yaml
components:
- overlays/openshift
```

A cluster administrator must approve this in step 10.

#### Node taints

**Skip this section** if the only taint on your nodes is `workload.sas.com/class=aml-screening`. The pods already tolerate it.

1. In `examples/scheduling/toleration-transformer.yaml`, replace `NODE_TAINT_KEY` and `NODE_TAINT_VALUE` with the key and value of the taint. If its effect is not `NoSchedule`, change `effect` too.
2. Add the file to the root `kustomization.yaml`:

   ```yaml
   transformers:
   - examples/scheduling/toleration-transformer.yaml
   ```

For each additional taint, copy the file, give its three `metadata.name` values new names, and add the copy to the list.

### Step 10: Build and deploy

1. Build the manifest:

   ```sh
   kustomize build . -o site.yaml
   ```

2. Check that no placeholder is left and that every hostname and the PVC name are set. Both commands must print nothing:

   ```sh
   grep -rn '{{' configuration
   grep -nE '\{\{|_(HOSTNAME|PVC_NAME)$' site.yaml
   ```

3. **OpenShift only, first deployment:** ask a cluster administrator to run this command. It creates only the service account and its permission:

   ```sh
   kubectl apply -f site.yaml -l app.kubernetes.io/name=aml-screening-solr
   ```

4. Deploy:

   ```sh
   kubectl apply -f site.yaml
   ```

> **Warning:** `site.yaml` contains passwords. Do not commit it, and share it only with people who are allowed to see them.

### Step 11: Connect to the SAS root proxy

**Only for Contour on the SAS Viya hostname.** Until you do this, the public paths do not work.

1. Copy `examples/network/projectcontour.io/httpproxy/root-httpproxy-includes-transformer.yaml` to the `site-config` folder of your **SAS Viya** deployment.
2. In the copy, replace `AML_SCREENING_NAMESPACE` and `SAS_VIYA_NAMESPACE`. If AML Screening is in the SAS Viya namespace, both have the same value.
3. Add the copy under `transformers` in the **SAS Viya** `kustomization.yaml`.
4. Build and apply SAS Viya, the way you normally do.

Do not edit the SAS root proxy directly in the cluster: the next SAS Viya update would remove the change.

### Step 12: Verify the deployment

1. Check the pods:

   ```sh
   kubectl -n <namespace> get pods -l app.kubernetes.io/part-of=aml-screening
   ```

   Every pod must be `Running` and ready. The `solr-initialization` pod must be `Completed`.

2. Check the Solr initialization. The last line must contain `Solr initialization completed`. The job is deleted one hour after it finishes.

   ```sh
   kubectl -n <namespace> logs job/aml-screening-solr-initialization
   ```

3. Check the certificates that a service trusts. The log lists each one as `Added`, and the last line must contain `Truststore creation completed`:

   ```sh
   kubectl -n <namespace> logs deployment/aml-screening-name-screening -c truststore
   ```

4. Check the network, with the command for your option:

   | Option | Command | Expected result |
   |---|---|---|
   | Contour | `kubectl -n <namespace> get httpproxy` | `STATUS` is `valid` |
   | NGINX Ingress | `kubectl -n <namespace> get ingress` | `PORTS` is `80`, or `80, 443` with TLS |
   | OpenShift Route | `kubectl -n <namespace> get route` | `HOST/PORT` shows the hostname, not an error. With TLS, `TERMINATION` is `edge/Redirect` |

5. **OpenShift only:** check that Solr and ZooKeeper use the right permission. The command must print `nonroot-v2` twice:

   ```sh
   kubectl -n <namespace> get pod aml-screening-solr-server-0 aml-screening-zookeeper-server-0 \
     -o jsonpath='{range .items[*]}{.metadata.annotations.openshift\.io/scc}{"\n"}{end}'
   ```

### Step 13: Load the Solr data

The Solr collections are empty after the first deployment. Screening finds no matches until you load them.

1. Load these six collections, **one at a time**:

   - `entity`
   - `Individual_entity`
   - `org_entity`
   - `entity_identifier`
   - `party-dim`
   - `High_Risk_Country`

   Start the load of one collection. This deletes its current data first:

   ```sh
   kubectl -n <namespace> exec aml-screening-solr-server-0 -- \
     curl -sS "http://localhost:8983/solr/<collection>/dataimport?command=full-import&commit=true&clean=true"
   ```

   Check its progress. Start the next collection only when the status is `idle` and the message says `Indexing completed`:

   ```sh
   kubectl -n <namespace> exec aml-screening-solr-server-0 -- \
     curl -sS "http://localhost:8983/solr/<collection>/dataimport?command=status"
   ```

2. Run the daily import once. It also fills the two other collections, `delta-watchlist` and `delta-party-dim`:

   ```sh
   kubectl -n <namespace> create job solr-import-manual --from=cronjob/aml-screening-solr-import
   kubectl -n <namespace> logs -f job/solr-import-manual
   ```

   Every collection must show `SUCCESS`, except `High_Risk_Country`, which shows `NO_QUERY`. The last line must contain `Solr import completed`.

3. Delete the manual job:

   ```sh
   kubectl -n <namespace> delete job solr-import-manual
   ```

> **Known limitation:** the daily import does not update `High_Risk_Country`. When its data changes, repeat its load from item 1.

The deployment is complete.

## Maintenance

### Apply a change

1. Edit the files.
2. Delete the finished initialization job, because Kubernetes cannot change an existing job. This does not delete any Solr data:

   ```sh
   kubectl -n <namespace> delete job aml-screening-solr-initialization --ignore-not-found
   ```

3. Repeat [step 10](#step-10-build-and-deploy).
4. If you changed a `configmap.yaml` in `base/`, or `configuration/common-config.yaml`, restart the services. They read it only when they start:

   ```sh
   kubectl -n <namespace> rollout restart deployment -l app.kubernetes.io/part-of=aml-screening
   ```

   For Solr or ZooKeeper, use `statefulset` instead of `deployment`.

After a change in `config.properties` or `config.secret.properties`, the services restart by themselves.

If you deleted and recreated a Solr collection, also repeat its load from [step 13](#step-13-load-the-solr-data).

### Remove a service

1. Leave out the service, as described in [Services](#services). If it is in the SAS root proxy, build and apply SAS Viya first, so that the proxy never points to a missing service.
2. [Apply the change](#apply-a-change). This does not delete what is already in the cluster.
3. Delete the service from the cluster. For example:

   ```sh
   kubectl -n <namespace> delete deployment,service,configmap -l app.kubernetes.io/name=aml-screening-adhoc-notifier
   ```

   If it has a public path, also delete its network resource. Use `httpproxy`, `ingress` or `route`:

   ```sh
   kubectl -n <namespace> delete <type> aml-screening-adhoc-notifier
   ```

To add the service again, remove the `#`, restore its entry in the root proxy file, and apply the change.

### Renew certificates

| What changed | Your setup | What to do |
|---|---|---|
| Hostname certificate | Contour on the SAS Viya hostname, or TLS is off | Nothing |
| Hostname certificate | Uses the secret `sas-ingress-certificate` | Nothing |
| Hostname certificate | Uses the files in `configuration/tls-certificates/ingress/` | Replace the files ([8.2](#82-prepare-the-certificate-files)), then [apply the change](#apply-a-change) |
| CA generated by SAS Viya | SAS Viya namespace | Restart the services with the command below |
| Any CA file you added in step 6 | Both | Replace the file, then [apply the change](#apply-a-change) |

```sh
kubectl -n <namespace> rollout restart deployment -l app.kubernetes.io/part-of=aml-screening
```

## Security

- **Solr has no login.** Anyone who can reach `/solr` can read and change its data. Restrict access to this path, or do not publish it. The services do not need the public path.

  To stop publishing it:

  1. Remove `aml-screening-solr-server.yaml` from the `kustomization.yaml` of your network overlay, in `overlays/network/`.
  2. **Contour only:** also remove the `aml-screening-solr-server` entry from the root proxy file you use, `root-httpproxy-includes-transformer.yaml` or `root-httpproxy.yaml`. If you use the SAS Viya hostname, apply SAS Viya before AML Screening, so that the SAS proxy never points to a missing one.
  3. If it was already deployed, delete the old resource. Use `httpproxy`, `ingress` or `route`:

     ```sh
     kubectl -n <namespace> delete <type> aml-screening-solr-server
     ```

- **Passwords are in plain text or base64** in `configuration/config.secret.properties`, `configuration/docker.config.json` and `site.yaml`. Limit who can read these files.
- **All the services receive the same passwords**, except the registry login. Anyone who can open a shell in a pod can read them.
- **Routes without the cert-utils operator contain the private key.** Anyone who can read the Routes in the namespace, or `site.yaml`, can read the key.

## Troubleshooting

| Problem | Likely cause | What to do |
|---|---|---|
| Pod stays `Pending` | Wrong storage class or PVC name, node taint, or not enough CPU or memory | Run `kubectl -n <namespace> describe pod <pod>` and read the events |
| Pod shows `ImagePullBackOff` | Wrong image name, tag or registry login | Check `examples/registry/mirror.yaml`, and the login in `configuration/docker.config.json` |
| Solr pod stays at `Init` | ZooKeeper is not ready | Check the pod `aml-screening-zookeeper-server-0` and its log. Solr starts by itself when ZooKeeper is ready |
| Pod of a service fails at `Init` | Invalid certificate file | Run `kubectl -n <namespace> logs <pod> -c truststore`, then correct the file from step 6 |
| Service log shows `Could not resolve placeholder` | A value is missing from `config.properties` or `config.secret.properties` | Add the value that the message names, then [apply the change](#apply-a-change) |
| Service cannot connect or log in to SAS Viya | Hostname does not resolve in the cluster, untrusted certificate, or wrong user or password | Check the service log, then steps 3, 4 and 6 |
| Public path returns `404` with Contour | The root proxy does not include the services | Check step 7 or 11 |
| Route shows `HostAlreadyClaimed` | OpenShift rejects the hostname in a second namespace | See [OpenShift Route](#openshift-route) |
| Screening finds no matches | The Solr collections are empty | Do step 13 |
| Daily import fails | A collection failed to load | Read the log of the import job, then the log of `aml-screening-solr-server-0` |
| OpenShift does not create the Solr or ZooKeeper pod | The permission is missing | Do item 3 of step 10 |
| OpenShift pod logs `Permission denied` | The image cannot write as a random user | Report the service and the path to the development team |
