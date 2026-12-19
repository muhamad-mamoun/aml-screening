# AML Screening: what changed from the old project

The old project was two separate deployments, one for the screening services and one for Solr and ZooKeeper, with several manual steps. It is now one Kustomize project, deployed with one build and one apply.

## What you need to do differently

- **Push a new image tag for every release.** The old setup used `latest` and always pulled it. The new one uses a fixed tag, and a node does not pull a tag again if it already has it.
- **Use the new image names** in the table below.
- **Change Solr configuration in `images/solr/configsets/`**, then rebuild the Solr image with a new tag. Do not copy files into the Solr pod.
- **Use variables for the databases in `data-config.xml`**, such as `${AML_DB_HOSTNAME}` and `${AML_DB_PASSWORD}`. Never write real hosts or passwords there.
- **Do not hard-code hostnames or IPs.** Use the new service names.

## Manual steps that are now automated

| Before | Now |
|---|---|
| Fill in `env.config`, run `install.sh`, then deploy the services separately | One `kustomize build` and `kubectl apply` |
| Copy the JAR files into the Solr pod with `initalize_cluster.sh` | Included in the Solr image |
| Copy the configsets into the pod with `pushconfigsets.sh` | Included in the Solr image, uploaded by a job on each deployment |
| Edit the database host and password in every `data-config.xml` | Filled in by the job, from a Secret |
| Create the Solr collections by hand | Created by the same job, or reloaded if they exist |
| Run the Solr imports outside this project | A daily job at 04:00, with a log and a status for each collection |
| Build a `truststore.jks` with `keytool` | Built when each pod starts, from a CA certificate file |

Still manual: the **first full load** of Solr, encrypting the passwords, and adding the services to the SAS root proxy when Contour is used.

## Names

| Old | New service name | New image name |
|---|---|---|
| `name-screening` | `aml-screening-name-screening` | `name-screening` |
| `batch-screening` | `aml-screening-batch-screening` | `batch-screening` |
| `adhoc-notifier` | `aml-screening-adhoc-notifier` | `adhoc-notifier` |
| `disposition-feedback` | `aml-screening-disposition-feedback` | `disposition-feedback` |
| `online-notifier` | `aml-screening-online-notifier` | `online-notifier` |
| `offline-notifier` | `aml-screening-offline-notifier` | `offline-notifier` |
| `swift` | `aml-screening-swift-gateway` | `swift-gateway` |
| `swift-notifier` | `aml-screening-swift-notifier` | `swift-notifier` |
| `solr-aml` | `aml-screening-solr-server` | `solr-server` |
| `zookeeper-aml` | `aml-screening-zookeeper-server` | `zookeeper-server` |

`spring.application.name` now matches the new service name. The configuration file names inside the containers did not change.

## Other differences

**Applications**

- The public prefix is removed before the request reaches the service: `/screening/api/v1/...` arrives as `/api/v1/...`.
- The services reach Solr and ZooKeeper inside the cluster, no longer through the public URL.
- The properties files contain no hostnames or credentials. They use variables such as `${AML_DB_HOSTNAME}`, which the service reads from its environment when it starts. Do the same for new settings that change per customer.
- The host entry with a fixed IP is gone. Hostnames must resolve through DNS.
- Health checks and CPU and memory limits were added. The Java services are limited to 3 GiB.
- The `online-notifier` Service pointed to the wrong port (8082) and the wrong pods. It now uses 8183.
- `disposition-feedback` no longer has built-in defaults for the callback URL and counterparty code. They must be set for each customer.
- The two SWIFT services were turned off. They are now included, and can be left out.

**Solr**

- The image no longer needs `sudo` or root. Only the data is on the volume.
- The collections are now `entity`, `Individual_entity`, `org_entity`, `entity_identifier`, `party-dim`, `High_Risk_Country`, `delta-watchlist` and `delta-party-dim`. The old project's other configsets, such as `RTS` and `entity_address`, are not included.
- The PostgreSQL driver is now 42.7.15.

**Deployment**

- Every service except `name-screening`, `batch-screening`, Solr and ZooKeeper can be left out of a deployment.
- Kubernetes Ingress and OpenShift Route are supported, as well as Contour.
- All customer values are placeholders.

## Questions for you

1. **`batch-screening` runs 2 replicas, as before. Is that safe?** Each replica has its own 06:00 schedule, and we found no lock in the scheduler, so the batch may run twice. If it is not safe, we will use 1 replica.
2. **Should `High_Risk_Country` use a full import?** The daily delta import loads nothing, because its `data-config.xml` has no delta query.
3. **How should ended records be removed from Solr?** The delta queries only remove records that ended on the current date. With a 04:00 run, records that ended later the day before stay in Solr and can still match.
4. **Is 04:00 local time or UTC?** No time zone is set, so it is normally UTC.
5. **Can you send the two SWIFT images?** They are not in the image archive we received.
