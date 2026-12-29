# Connect OpenShift Lightspeed to IBM watsonx.ai

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Install the OpenShift Lightspeed operator, connect it to IBM watsonx.ai, ask the assistant about your cluster, and run the update risk assessment.

Time: 30 minutes

This is part 1 of 2. [Part 2](agent.md) adds the agent that finds a fault and proposes a fix you approve.

By the end of this tutorial you will have:

- the OpenShift Lightspeed operator, installed from the `stable` channel;
- an `OLSConfig` resource that connects the assistant to a watsonx.ai model;
- an answer from the assistant to a question that needs live cluster data, with the tools it called;
- the update risk assessment, opened from the console and read;
- a cluster with everything this part added removed again.

![The OpenShift Lightspeed chat. A cluster administrator asks a question in the chat panel in the console. The lightspeed-app-server pod in the namespace openshift-lightspeed sends it with tool output to the watsonx.ai Runtime model ibm/granite-4-h-small. The app server calls the OpenShift MCP server, which reads from the cluster API. The Lightspeed operator reads the OLSConfig named cluster, which configures the app server, and the secret watsonx-credentials supplies the API key.](images/lightspeed-chat.drawio.svg)

[Download the diagram](images/lightspeed-chat.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial. Grey labels were already there.

1. The Lightspeed operator is installed from the `stable` channel in the namespace `openshift-lightspeed` (step 2).
2. The `OLSConfig` named `cluster` names the watsonx.ai endpoint, the project ID, the secret and the model (step 3).
3. The `lightspeed-app-server` pod sends your question, the conversation and the tool output to watsonx.ai (steps 3 and 4).
4. The `openshift-mcp-server` pod gives the model tools that read cluster state (steps 3 and 4).
5. The chat panel in the console, which also opens the update risk assessment (steps 4 and 5).

## Chat or agent

OpenShift Lightspeed has two parts. They do different jobs and accept different model providers.

- **The chat** (this page) answers questions in a panel in the web console. It looks up live cluster data through the OpenShift MCP server and explains what it finds. It also runs the update risk assessment. It accepts watsonx.ai.
- **The agent** ([part 2](agent.md)) fixes a fault in three stages: analysis, execution and verification. By default, a cluster administrator approves each stage before it starts. It does not accept watsonx.ai; it accepts Anthropic, Google Cloud Vertex, OpenAI, Azure OpenAI and AWS Bedrock.

The chat can change the cluster, but by default it asks you first. A test with this page's `OLSConfig` showed:

- **It has tools that change and delete resources.** Asked to add a label to a config map, the chat called `resources_create_or_update`. Asked to delete the config map, it called `resources_delete`. These tools act with the permissions of the user who asks. Red Hat's operator spec says the same ([operator spec](https://github.com/openshift/lightspeed-operator/blob/main/.ai/spec/what/ocpmcp.md)); the chat service README says the tools are read-only ([service README](https://github.com/openshift/lightspeed-service/blob/main/README.md)), which is wrong for this release.
- **It asks for approval before such a tool runs.** Both calls stopped and waited for approval, and the config map did not change. After the call was approved, the label was applied.
- **Tools that only read run without approval.** That is why the questions in step 4 and step 5 ran with no prompt.

The setting behind this is `toolsApprovalConfig` in the `OLSConfig`: `never`, `always`, or `tool_annotations` (ask unless the tool declares itself read-only). This page's `OLSConfig` does not set it, and the operator then applies `tool_annotations`. Red Hat's service spec gives `never` as the default of the service itself ([tools spec](https://github.com/openshift/lightspeed-service/blob/main/.ai/spec/how/tools.md)), so a chat service set up without the operator could behave differently. Setting `never` lets the chat change the cluster with no prompt; that was not tested.

The safety inspection error from step 4 was common in this test: it ended two of three attempts at the label request before any approval, and it also appeared after the approved change had been made. The change still took effect.

The agent's safeguards go further: each stage runs in a short-lived pod with permissions granted only for that run, and the default approval policy asks a cluster administrator to approve every stage.

<!-- ev: chat-write-tools -->
<!-- ev: chat-approval-setting -->
<!-- ev: approval-defaults -->
<!-- ev: agent-secret-key -->

## Terms used in this page

- **OpenShift Lightspeed**: a generative AI assistant built into the OpenShift web console.
- **OLSConfig**: the custom resource that configures the assistant. One resource named `cluster` is allowed.
- **LLM provider**: the service that hosts the large language model. Lightspeed sends your questions and cluster data to it.
- **MCP server**: a Model Context Protocol server. The OpenShift MCP server gives the model tools that read cluster state. Lightspeed runs one for you.
- **Update risk assessment**: a console feature that opens the assistant with a ready-made prompt to check how ready the cluster is for an update.
- **watsonx.ai Runtime**: the IBM service that serves foundation models, such as `ibm/granite-4-h-small`.

## Before you begin

You need:

- A cluster running OpenShift 5.0 or later, `oc` logged in as a cluster administrator, and the web console open in a browser.
- Outbound access from the cluster to `registry.redhat.io` and to your watsonx.ai endpoint.
- A watsonx.ai project that has a watsonx.ai Runtime instance associated with it. See [Creating a project](https://dataplatform.cloud.ibm.com/docs/content/wsj/manage-data/create-project.html) and [Setting up the watsonx.ai Runtime service](https://www.ibm.com/docs/en/software-hub/5.1.x?topic=setup-watsonxai-runtime).
- A service ID that is a member of that project, and an API key for the service ID. See [Creating a service ID](https://cloud.ibm.com/docs/iam?topic=iam-serviceids) and [Creating an API key](https://cloud.ibm.com/docs/iam?topic=iam-serviceidapikeys).
- A secret named `watsonx-credentials` in the namespace `openshift-lightspeed`, with the API key in the key `apitoken`. To make it, create a watsonx.ai project and a service ID that is a member of the project, create an API key for the service ID, and store the key in the secret with these two commands. The second waits for you to paste the API key and does not show it.

```sh
oc create namespace openshift-lightspeed
read -rs APITOKEN; oc create secret generic watsonx-credentials -n openshift-lightspeed --from-literal=apitoken="$APITOKEN"; unset APITOKEN
```

The manifest `02-olsconfig-watsonx.yaml` holds the region `eu-de`, the placeholder `<your-watsonx-project-id>` and the model `ibm/granite-4-h-small`. Replace the region and the project ID with yours.

Run the commands from this folder, `tutorials/lightspeed`. Download the files for this tutorial from this page: [openshift-v5-lightspeed.tar.gz](../../openshift-v5-lightspeed.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Check the cluster, the catalog and the secret

Check that the operator is in the catalog, that its secret exists, and what updates the cluster offers. This step changes nothing.

```sh
oc get packagemanifest lightspeed-operator -n openshift-marketplace -o jsonpath='{range .status.channels[*]}{.name}{" -> "}{.currentCSV}{"\n"}{end}'; \
oc get secret watsonx-credentials -n openshift-lightspeed -o jsonpath='{.metadata.name}{" keys: "}{.data}{"\n"}' | sed 's/:"[^"]*"/:<hidden>/g'; \
oc adm upgrade
```

```text
alpha -> lightspeed-operator.v2.0.1
stable -> lightspeed-operator.v2.0.1
watsonx-credentials keys: {"apitoken":<hidden>}
Cluster version is 5.0.1

Upstream is unset, so the cluster will use an appropriate default.
Channel: stable-5.0 (available channels: candidate-5.0, candidate-5.1, fast-5.0, stable-5.0)
No updates available. You may still upgrade to a specific release image with --to-image or wait for new updates to be available.
```

Look at the channel list: the operator offers a `stable` channel. Look at the secret line: it lists the key `apitoken`. Look at the last lines: they say whether the cluster has an update available. Part 1 step 5 depends on that answer.

<!-- ev: catalog-channels -->

## Step 2: Install the operator

The operator supports one install mode, OwnNamespace, so the operator group targets its own namespace. Apply an operator group and a subscription to the `stable` channel, then wait for the install to finish.

```sh
oc apply -f 01-operator.yaml
oc wait csv -n openshift-lightspeed -l operators.coreos.com/lightspeed-operator.openshift-lightspeed --for=jsonpath='{.status.phase}'=Succeeded --timeout=600s
```

```text
operatorgroup.operators.coreos.com/openshift-lightspeed created
subscription.operators.coreos.com/lightspeed-operator created
clusterserviceversion.operators.coreos.com/lightspeed-operator.v2.0.1 condition met
```

The wait ends when the cluster service version reports `Succeeded`. For the first minute or two after the apply, the wait can stop at once with `error: no matching resources found`, because the cluster service version does not exist yet. Wait a minute and run the `oc wait` command again. Step 3 fails with `no matches for kind "OLSConfig"` until the install has finished.

Check that the operator added its custom resource definition:

```sh
oc get crd olsconfigs.ols.openshift.io
```

```text
NAME                          CREATED AT
olsconfigs.ols.openshift.io   2026-11-12T10:46:04Z
```

<!-- ev: operator-install-modes -->

## Step 3: Connect watsonx.ai

Apply the `OLSConfig`. It names the watsonx.ai endpoint, the project ID, the secret that holds the API key, and the model, and it turns on the OpenShift MCP server with `introspectionEnabled`.

```sh
oc apply -f 02-olsconfig-watsonx.yaml
oc wait olsconfig cluster --for=condition=ApiReady --timeout=600s
```

```text
olsconfig.ols.openshift.io/cluster created
olsconfig.ols.openshift.io/cluster condition met
```

The operator also installs the agent's operator and console plugin, an OpenTelemetry collector and a knowledge service (`lightspeed-rhokp`). In two runs the pods took between 2.5 and 5 minutes to settle, and the database restarted once on the way. Wait until all nine pods are `Running` and `Ready`.

```sh
oc get pods -n openshift-lightspeed
```

```text
NAME                                                              READY   STATUS    RESTARTS      AGE
lightspeed-agentic-console-plugin-7c59566ff-kwkjd                 1/1     Running   0             83s
lightspeed-agentic-operator-controller-manager-54ccdbb48c-vslcv   1/1     Running   0             2m25s
lightspeed-app-server-545bb8dc7f-tqbzf                            2/2     Running   0             84s
lightspeed-console-plugin-696d8b7d6d-nfccc                        1/1     Running   0             88s
lightspeed-operator-controller-manager-6bd854f8bf-xz5k9           1/1     Running   0             2m25s
lightspeed-otel-collector-69c7859d85-r77pq                        2/2     Running   0             86s
lightspeed-postgres-server-5f5b76547f-q64fw                       1/1     Running   1 (76s ago)   87s
lightspeed-rhokp-579659fc64-f9vs7                                 1/1     Running   0             84s
openshift-mcp-server-6c6b57bf4c-zrlbr                             1/1     Running   0             85s
```

The `OLSConfig` for `watsonx` needs `projectID`; the resource is rejected without it ([OLSConfig API reference](https://github.com/openshift/lightspeed-operator/blob/main/docs/olsconfig-ols-openshift-io-v1alpha1.adoc)). The key in the secret must be named `apitoken` ([operator README](https://github.com/openshift/lightspeed-operator/blob/main/README.md)).

<!-- ev: watsonx-fields -->

## Step 4: Ask the assistant about your cluster

In the web console, reload the page and ask the assistant a question that needs live data.

1. Reload the browser tab so the console loads the new plugin.
2. The **Red Hat OpenShift Lightspeed** panel can open by itself after the reload. If it does not, select the Lightspeed button in the lower-right corner.
3. In **Ask a question...**, enter this question: `Which pods in the openshift-lightspeed namespace are not ready, and why?`

![The Lightspeed chat in the console. The first question ended in an error about a failed safety inspection; the same question asked again returned an answer that says no pods are unhealthy and lists the nine pods, with the tool call pods_list_in_namespace shown above it.](images/chat-answer.png)

The answer said that no pods were unhealthy and listed the nine pods. It took 25 to 30 seconds. Under the answer, small labels named `pods_list_in_namespace` and `pods_get` show the tools the model called through the OpenShift MCP server.

The first time the question was asked, it failed with `Lightspeed stopped the operation because a tool result failed the safety inspection`. Asking the same question again worked. If you see that error, ask again.

<!-- ev: chat-answer -->

What the model sees: the OpenShift MCP server blocks `Secret` and RBAC resources, so their content does not reach the model through it ([operator spec](https://github.com/openshift/lightspeed-operator/blob/main/.ai/spec/what/ocpmcp.md)). Your question, the conversation, and the output of each tool call go to your watsonx.ai endpoint.

<!-- ev: mcp-denied -->

## Step 5: Run the update risk assessment

Open the update assessment from the cluster settings page.

1. In the console, go to **Administration** > **Cluster Settings**.
2. On the **Details** tab, find the **AI assessment** section.
3. Select **Precheck your cluster with AI**.

![The AI assessment section on the Cluster Settings page. A Cluster health card says Cluster 5.0.1 is up to date and offers the button Precheck your cluster with AI. Below it, a warning says cluster updates are irreversible.](images/ai-assessment.png)

The assessment opens the assistant with a ready-made prompt. The assistant called `resources_get` and `resources_list`, reported `Available=True` and `Degraded=False`, found no blockers and called the cluster upgrade-ready, in about 20 seconds. Red Hat states that the result depends on the model calling the OpenShift MCP tools correctly, and that you should check it against the cluster before you act ([Analyzing update risk and status using AI](https://github.com/openshift/openshift-docs/blob/main/modules/update-assessment-ai.adoc)).

With no update available, the **Cluster health** card showed `Cluster 5.0.1 - Up to Date` and the button was still offered.

<!-- ev: update-assessment -->
<!-- ev: update-risk-no-update -->

## Clean-up

Remove everything this part added. The namespace and the `watsonx-credentials` secret stay, because part 2 and other work can use them.

```sh
oc delete olsconfig cluster
oc delete -f 01-operator.yaml
oc delete csv -n openshift-lightspeed -l operators.coreos.com/lightspeed-operator.openshift-lightspeed
oc get pods,olsconfig -n openshift-lightspeed
```

```text
olsconfig.ols.openshift.io "cluster" deleted
operatorgroup.operators.coreos.com "openshift-lightspeed" deleted from openshift-lightspeed namespace
subscription.operators.coreos.com "lightspeed-operator" deleted from openshift-lightspeed namespace
clusterserviceversion.operators.coreos.com "lightspeed-operator.v2.0.1" deleted from openshift-lightspeed namespace
NAME                                                                  READY   STATUS        RESTARTS   AGE
pod/lightspeed-agentic-operator-controller-manager-54ccdbb48c-vslcv   0/1     Completed     0          7m59s
pod/lightspeed-app-server-545bb8dc7f-tqbzf                            2/2     Terminating   0          6m58s
pod/lightspeed-operator-controller-manager-6bd854f8bf-xz5k9           0/1     Completed     0          7m59s
pod/lightspeed-rhokp-579659fc64-f9vs7                                 1/1     Terminating   0          6m58s
```

The operator's custom resource definitions stay on the cluster after the operator is removed. List them with `oc get crd | grep -E 'ols.openshift.io|agentic.openshift.io'`; delete them with `oc delete crd <name>` only if no other work uses them.

To remove the secret and the namespace too, run `oc delete namespace openshift-lightspeed`. To remove the watsonx.ai resources behind them, delete the service ID with its key, the watsonx.ai project and the service instances that you created for this tutorial.

## Next steps

- [Fix a failing deployment with the OpenShift Lightspeed agent](agent.md).
- Read the OLSConfig fields: [OLSConfig API reference](https://github.com/openshift/lightspeed-operator/blob/main/docs/olsconfig-ols-openshift-io-v1alpha1.adoc).
- See more ways to use the chat: IBM Developer's [Deploy and configure Red Hat OpenShift Lightspeed with IBM watsonx Runtime](https://developer.ibm.com/tutorials/deploy-configure-red-hat-openshift-lightspeed/) shows follow-up questions, attaching cluster resources to a question, troubleshooting alerts, and checking watsonx.ai usage. It was written before OpenShift 5 and does not cover the agent, the OpenShift MCP server or the update risk assessment.

## Where these come from

- OLSConfig API reference: [https://github.com/openshift/lightspeed-operator/blob/main/docs/olsconfig-ols-openshift-io-v1alpha1.adoc](https://github.com/openshift/lightspeed-operator/blob/main/docs/olsconfig-ols-openshift-io-v1alpha1.adoc)
- Lightspeed operator README: [https://github.com/openshift/lightspeed-operator/blob/main/README.md](https://github.com/openshift/lightspeed-operator/blob/main/README.md)
- Lightspeed operator spec, OpenShift MCP server: [https://github.com/openshift/lightspeed-operator/blob/main/.ai/spec/what/ocpmcp.md](https://github.com/openshift/lightspeed-operator/blob/main/.ai/spec/what/ocpmcp.md)
- Lightspeed service README: [https://github.com/openshift/lightspeed-service/blob/main/README.md](https://github.com/openshift/lightspeed-service/blob/main/README.md)
- Lightspeed service tools spec: [https://github.com/openshift/lightspeed-service/blob/main/.ai/spec/how/tools.md](https://github.com/openshift/lightspeed-service/blob/main/.ai/spec/how/tools.md)
- Analyzing update risk and status using AI: [https://github.com/openshift/openshift-docs/blob/main/modules/update-assessment-ai.adoc](https://github.com/openshift/openshift-docs/blob/main/modules/update-assessment-ai.adoc)
- IBM watsonx: Creating a project: [https://dataplatform.cloud.ibm.com/docs/content/wsj/manage-data/create-project.html](https://dataplatform.cloud.ibm.com/docs/content/wsj/manage-data/create-project.html)
- IBM Software Hub: Setting up the watsonx.ai Runtime service: [https://www.ibm.com/docs/en/software-hub/5.1.x?topic=setup-watsonxai-runtime](https://www.ibm.com/docs/en/software-hub/5.1.x?topic=setup-watsonxai-runtime)
- IBM Cloud: Creating a service ID: [https://cloud.ibm.com/docs/iam?topic=iam-serviceids](https://cloud.ibm.com/docs/iam?topic=iam-serviceids)
- IBM Cloud: Creating an API key: [https://cloud.ibm.com/docs/iam?topic=iam-serviceidapikeys](https://cloud.ibm.com/docs/iam?topic=iam-serviceidapikeys)
- IBM Developer: Deploy and configure Red Hat OpenShift Lightspeed with IBM watsonx Runtime: [https://developer.ibm.com/tutorials/deploy-configure-red-hat-openshift-lightspeed/](https://developer.ibm.com/tutorials/deploy-configure-red-hat-openshift-lightspeed/)
