# openshift-v5

Tutorials that each try one new feature of Red Hat OpenShift 5 and OpenShift Virtualization 5.0 on a real cluster. Every tutorial lists what you need, gives the steps with the commands, and shows what each step produced. The manifests and scripts that the steps use are in the same folder, so you can run them again.

This is not an IBM product and not a Red Hat product. It is not supported by IBM or by Red Hat.

## Status

The tutorials were run in November 2026. They ran on single-node, two-node and three-node OpenShift 5.0 clusters on IBM Cloud, and some used OpenShift Data Foundation 4.22. The output shown in each tutorial comes from those runs, so names, addresses and timings in your cluster will differ. One feature could not be run: native VM templates (a product defect in 5.0.0). The SELinux mount readiness tutorial uses a stand-in storage driver, because no driver on the test cluster supports the mount option. The page `docs/whats-new.md` lists what is new in OpenShift 5, what was tried and what was not.

## What is here

| Path | What it holds |
|------|---------------|
| `tutorials/README.md` | The list of tutorials, grouped by area, in a reading order |
| `tutorials/<feature>/README.md` | One tutorial |
| `tutorials/<feature>/` | The manifests and scripts that the tutorial uses |
| `docs/whats-new.md` | What is new in OpenShift 5, with sources, and the features chosen for testing |

## Requirements

Each tutorial states its own requirements. In general you need:

- `oc` logged in as a cluster administrator to an OpenShift 5.0 cluster with OpenShift Virtualization 5.0 installed. Some tutorials also need OpenShift Data Foundation, the Migration Toolkit for Virtualization or OpenShift Lightspeed.
- `virtctl`, `jq` and a shell.
- A test cluster. Several tutorials change cluster-wide settings, so do not run them on a cluster that others depend on.

## Use

```
git clone https://github.com/commsology/openshift-v5.git
cd openshift-v5/tutorials/gateway-api
```

Open the `README.md` in the tutorial folder and follow its steps from that folder. The tutorials use example names, such as `sno-v5` and `<your-watsonx-project-id>`. Replace them with your own values where the tutorial says so. Nothing needs to be built.

## Read online

The tutorials are also at <https://www.commsology.com/tutorials/openshift-v5/>, with each folder of files offered as one download.

## Licence

Apache License 2.0. See `LICENSE`.

## Contributions

This repository is published from a private source repository, and each publish replaces its files. Pull requests and issues are not accepted here. To contact the author, use the contact details on <https://www.commsology.com>.
