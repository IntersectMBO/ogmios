+++
title = "Running with Docker"
chapter = false
weight = 3
+++

## 🐳 Overview

The easiest way to get started with Ogmios is to use [docker](https://www.docker.com/). This guide won't cover installing docker, so make sure you have the Docker daemon installed and running.

Ogmios docker images come in two flavours: `cardano-node-ogmios` and `ogmios`. The former is used to run a single container that bundles both a Cardano-node and an Ogmios server running side-by-side. It is likely the easiest way to get started. The latter is a standalone Ogmios server, and you'll need to run that container in orchestration with a cardano-node; this is made relatively easy with [Docker compose](https://docs.docker.com/compose/).

Images are uploaded to the [GitHub container registry](https://github.com/orgs/IntersectMBO/packages?repo_name=ogmios)
and are tagged using release versions combined with the supported network name,
or with `:latest` if you're living on the edge. If using the `mainnet` image
you can omit the network name.

| image               | repository                                                                                      | tags               |
| ---                 | ---                                                                                             | ---                |
| cardano-node-ogmios | [ghcr.io/intersectmbo/cardano-node-ogmios](https://github.com/IntersectMBO/ogmios/pkgs/container/cardano-node-ogmios) | `latest`<br/>`latest-{NETWORK}`<br/>`v*.*.*_{CARDANO_NODE_VERSION}`<br/>`v*.*.*_{CARDANO_NODE_VERSION}-{NETWORK}` |
| ogmios              | [ghcr.io/intersectmbo/ogmios](https://github.com/IntersectMBO/ogmios/pkgs/container/ogmios)                           | `latest`<br/>`v*.*.*` |

Supported NETWORK names:

- `mainnet`
- `preview`
- `preprod`

The `cardano-node-ogmios` images take their configuration from the cardano-node image that they are built on. All its files, genesis files included, are in `/config/cardano-node`.

{{% notice info %}}
Building images from sources is currently not available. Building is done outside of Docker to produce a binary static executable which is then mounted as an image. Hence, building the docker image assumes that you've built the application to begin with. The [Dockerfile](https://github.com/IntersectMBO/ogmios/blob/master/Dockerfile) expects a pre-built executable in the folder `server/bin`.<br/><br/>
Refer to [the next section](/getting-started/building/) for building Ogmios. Then simply run `docker buildx build --target ogmios` to build ogmios' standalone or `docker buildx build` to build the default cardano-node + ogmios image.
{{% /notice %}}

## cardano-node-ogmios (easiest)

### Running

Assuming you've pulled or build the image (otherwise, see below), you can start a cardano-node with an ogmios server in one single command:

```console
$ docker run -it \
  --name cardano-node-ogmios \
  -p 1337:1337 \
  -v cardano-node-ogmios-mainnet-db:/db \
  ghcr.io/intersectmbo/cardano-node-ogmios:latest
```

Let's explore a bit the various options:

- `-it` is a shorthand for two options `-i` & `-t` to enable some interactive support with the container. This is necessary to pass OS signals (e.g. SIGINT from CTRL-C) from the host to the container.

- `--name` gives a name to the container, to easily identify it later in commands such as `docker container ps`.

- `-p` instruments docker to bind ports of the container to host. The image exposes 4 ports that can be bound to any (available) port of the host system. Here's the complete list of TCP ports exposed by the image:

  | Port Number | Description                                              |
  | ---         | ---                                                      |
  | 1337        | Ogmios port, for both the WebSocket and the HTTP server. |
  | 3000        | cardano-node's relay port                                |
  | 12788       | cardano-node's EKG port                                  |
  | 12798       | cardano-node's Prometheus port                           |

- `-v` mounts a shared volume with the container on your host machine, either via bind mounts or named volumes.

  | Mount Point | Description                                                                                                                                                                     |
  | ---         | ---                                                                                                                                                                             |
  | `db`        | Persist the cardano-node's database to avoid re-syncing the chain whenever a new container is run. This is done on every version upgrade and is recommended for most use-cases. Make sure to use different names for different networks as the data aren't compatible between them! |
  | `ipc`       | Bind `/ipc` to get access to the cardano-node's local socket if you use the image in a multi-container stack with an external Haskell client.                                   |

{{% notice info %}}
cardano-node 12.0.1 is a pre-release. The first start on an existing `/db` of cardano-node 11 replays the chain once, on every network, which takes a long time on mainnet. See the [cardano-node release notes](https://github.com/IntersectMBO/cardano-node/releases/tag/12.0.0).
{{% /notice %}}

Find more about run options in the docker user documentation.

## Ogmios standalone (more advanced)

### Running (bare hands)

Assuming that you have a cardano-node running, with its domain socket (`node.socket`) available under `./ipc`, you may start a standalone Ogmios container as follows:

```console
$ docker run --rm \
  --name ogmios \
  -p 1337:1337 \
  -v ./ipc:/ipc \
  ghcr.io/intersectmbo/ogmios:latest \
    --node-socket /ipc/node.socket \
    --node-config /config/mainnet/cardano-node/config.json \
    --host 0.0.0.0
```

Note that the `--host` argument is necessary to bind the server from within the container.

### Configuration

Configuration files are available from within the image under `/config` in folders named after the supported networks.

```sh
/config
 ├── mainnet
 │   └── cardano-node
 │       ├── alonzo-genesis.json
 │       ├── byron-genesis.json
 │       ├── checkpoints.json
 │       ├── config.json
 │       ├── conway-genesis.json
 │       ├── db-sync-config.json
 │       ├── dijkstra-genesis.json
 │       ├── mithril-signer-config.json
 │       ├── peer-snapshot.json
 │       ├── shelley-genesis.json
 │       ├── submit-api-config.json
 │       ├── topology.json
 │       └── tracer-config.json
 ├── preprod
 │   └── cardano-node
 │       ├── alonzo-genesis.json
 │       ├── byron-genesis.json
 │       ├── config.json
 │       ├── conway-genesis.json
 │       ├── db-sync-config.json
 │       ├── dijkstra-genesis.json
 │       ├── mithril-signer-config.json
 │       ├── peer-snapshot.json
 │       ├── shelley-genesis.json
 │       ├── submit-api-config.json
 │       ├── topology.json
 │       └── tracer-config.json
 └── preview
     └── cardano-node
         ├── alonzo-genesis.json
         ├── byron-genesis.json
         ├── checkpoints.json
         ├── config.json
         ├── conway-genesis.json
         ├── db-sync-config.json
         ├── dijkstra-genesis.json
         ├── mithril-signer-config.json
         ├── peer-snapshot.json
         ├── shelley-genesis.json
         ├── submit-api-config.json
         ├── topology.json
         └── tracer-config.json
```

### Running (docker-compose)

Alternatively, you may use Docker's [compose](https://docs.docker.com/compose/) to run either Ogmios standalone, or an orchestration of cardano-node and Ogmios talking to each other. Compose is a handy tool to orchestrate multiple services packaged as containers. It works from a compose file which is available in the project repository, get it via:

```console
$ git clone --depth 1 https://github.com/IntersectMBO/ogmios.git
$ cd ogmios
```

Then, starts the components stack using:

```console
$ docker-compose up
```

👆This will run and connect:

- A [Cardano node](https://github.com/intersectMBO/cardano-node/), connected to mainnet.
- An Ogmios server using the [latest released image](https://github.com/IntersectMBO/ogmios/pkgs/container/ogmios), listening to localhost on port: 1337.

Once finish, tear the stack down using:

```console
$ docker-compose down
```

The compose file needs Docker Compose 1.29 or later. On every start, it first copies the node configuration of the chosen network from the cardano-node image into a volume, which both services read.

{{% notice info %}}
cardano-node 12.0.1 is a pre-release. The first start on an existing `node-db` volume of cardano-node 11 replays the chain once, on every network, which takes a long time on mainnet.
{{% /notice %}}

#### Configuration

The compose file allows for minimal (albeit useful) configuration parameters via environment variables:

Variable      | Description                                                                                    | Values                          | Default
---           | ---                                                                                            | ---                             | ---
`NETWORK`     | Which Cardano network to connect to. This impacts both Ogmios and the underlying Cardano node. | `mainnet`, `preview`, `preprod` | `mainnet`
`OGMIOS_PORT` | Which ports to listen to (both for WebSockets and health endpoints)                            | Any valid port number.          | `1337`

{{% notice tip %}}
Ogmios doesn't use any form of persistent storage, but cardano-node does. The mainnet, preview and preprod databases are not compatible, so it is recommended to instrument docker-compose to use different namespaces for different networks (so that you can switch from one another without risking any database conflicts). Compose can do this easily by passing an extra flag: `--project-name`.
{{% /notice %}}

For example, for running cardano-node + ogmios on the preprod network, listening to tcp/1338, do:

```console
$ NETWORK=preprod OGMIOS_PORT=1338 docker-compose --project-name cardano-ogmios-preprod up
```
