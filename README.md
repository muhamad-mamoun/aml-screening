# AML Screening

Kustomize template for deploying AML Screening on Kubernetes or OpenShift, next to SAS Viya. It builds all the services into one manifest, `site.yaml`.

**To deploy it, follow the [deployment guide](DEPLOYMENT.md).**

> **Warning:** This is a template with placeholders. Make a private copy for each environment, and never commit real passwords to the template.

## Contents

- [Documentation](#documentation)
- [Components](#components)
- [Deployment options](#deployment-options)
- [Project layout](#project-layout)

## Documentation

| Document | Use it to |
|---|---|
| [DEPLOYMENT.md](DEPLOYMENT.md) | Deploy, verify, update and troubleshoot AML Screening |
| [CHANGES.md](CHANGES.md) | See what changed from the old project. Written for the development team |

## Components

| Service | Port | Public path | Purpose |
|---|---|---|---|
| `aml-screening-name-screening` | 8081 | `/screening` | Screens names online |
| `aml-screening-batch-screening` | 8184 | `/batchnotifier` | Screens names in batches |
| `aml-screening-adhoc-notifier` | 8083 | `/adhoc` | Handles ad hoc alerts |
| `aml-screening-disposition-feedback` | 8082 | `/dispositionfeedback` | Sends alert decisions back to the calling system |
| `aml-screening-online-notifier` | 8183 | None | Sends online alerts to SAS Viya |
| `aml-screening-offline-notifier` | 8186 | None | Sends offline alerts to SAS Viya |
| `aml-screening-swift-gateway` | 8087 | None | Handles SWIFT messages |
| `aml-screening-swift-notifier` | 8088 | None | Handles SWIFT alerts |
| `aml-screening-solr-server` | 8983 | `/solr` | Search index |
| `aml-screening-zookeeper-server` | 2181 | None | Stores the Solr configuration |

| Job | Runs | Purpose |
|---|---|---|
| `aml-screening-solr-initialization` | At deployment | Uploads the Solr configuration and creates the collections |
| `aml-screening-solr-import` | Every day at 04:00, in the cluster time zone | Loads new data from the databases into Solr |

The services read from the AML and SAS PostgreSQL databases, and connect to SAS Viya through its public hostname.

## Deployment options

| Option | Choices |
|---|---|
| Namespace | SAS Viya namespace (default) or a separate one |
| Network | Contour (default), NGINX Ingress or OpenShift Route |
| TLS | Off (default), or on with the SAS Viya certificate or your own |
| Services | All (default), or without the optional ones: `adhoc-notifier`, `disposition-feedback`, `online-notifier`, `offline-notifier` and the two SWIFT services |
| SWIFT storage | Off (default), or on when SWIFT is used |
| Platform | Kubernetes (default) or OpenShift |

See [Choose your options](DEPLOYMENT.md#choose-your-options) for the details and the steps of each one.

## Project layout

| Path | Content |
|---|---|
| `kustomization.yaml` | Selects what is deployed |
| `configuration/` | The values and passwords of the services: `config.properties`, `config.secret.properties` for the passwords, `docker.config.json` for the registry login, and the certificates. Also the settings that all the services share |
| `base/` | One folder per service, with its settings |
| `overlays/` | Network, Java truststore, SWIFT storage and OpenShift |
| `examples/` | Files to fill in and use as needed: registry, storage classes, network, TLS and node taints |
| `images/solr/` | Files to build the Solr image |
