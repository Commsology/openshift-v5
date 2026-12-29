# Fix a failing deployment with the OpenShift Lightspeed agent

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Let the OpenShift Lightspeed agent diagnose a failing deployment on OpenShift 5, review the fix it proposes, and approve each stage in the console.

Time: 40 minutes

This is part 2 of 2. It needs the operator from [part 1](README.md).

By the end of this tutorial you will have:

- a model provider, an agent and an approval policy that requires a person to approve every stage;
- an agent run, started with an `AgenticRun` resource, that finds the cause of a failing deployment;
- the agent's analysis and proposed fix, read in the console;
- an approved fix and verification, confirmed with `oc`;
- a cluster with the run, the fault and the agent configuration removed again.

![The Lightspeed agent fixing a failing deployment. In the namespace openshift-lightspeed, a cluster administrator approves each stage of the AgenticRun fix-web. The run goes to the Agent default, which uses the LLMProvider agent-llm and sends prompts to the Anthropic API. Each stage runs in its own sandbox pod, which patches the Deployment web in the namespace lightspeed-demo. The ApprovalPolicy cluster requires manual approval, and a secret holds the model key. The ConfigMap web-settings in lightspeed-demo holds the key Mode that the deployment fails to find.](images/lightspeed-agent.drawio.svg)

[Download the diagram](images/lightspeed-agent.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial. Grey labels were already there.

1. The secret `agent-llm-credentials` holds the model key (step 1).
2. The `Agent` named `default` and the `LLMProvider` named `agent-llm` send prompts to the Anthropic API (step 2).
3. The `ApprovalPolicy` named `cluster` makes every stage manual (step 2).
4. The `AgenticRun` named `fix-web` moves through analysis, execution and verification, and a person approves each stage in the console (steps 5 and 6).
5. Each stage runs in a sandbox pod in `openshift-lightspeed`; execution patches the deployment (steps 5 and 6).
6. The fault: the deployment `web` and the config map `web-settings` in `lightspeed-demo` (step 3).

## Terms used in this page

- **Agent run**: one `AgenticRun` resource. It holds a request in plain language and moves through analysis, execution and verification.
- **Stage**: one step of a run. Analysis reads the cluster and proposes options. Execution applies the option you pick. Verification checks that the fix worked.
- **Approval policy**: the `ApprovalPolicy` resource that says, for each stage, whether a person must approve it (`Manual`) or not (`Automatic`).
- **Sandbox**: the short-lived pod in which an agent stage runs, in `openshift-lightspeed`.
- **LLM provider**: the service that hosts the large language model. The agent supports `Anthropic`, `GoogleCloudVertex`, `OpenAI`, `AzureOpenAI` and `AWSBedrock`. It does not support watsonx.ai.

## Before you begin

You need:

- The result of [part 1, steps 2 and 3](README.md#step-2-install-the-operator): the operator installed and the `OLSConfig` applied. Without the `OLSConfig`, the agent's operator waits for its configuration, runs get no status, and the console has no **Agentic Runs** section.
- A cluster that has been at OpenShift 5.0 or later since its last completed update. The agent parts of the operator run only then.
- `oc` logged in as a cluster administrator. Only members of the `system:cluster-admins` group can approve a stage.
- An Anthropic API key. The manifest uses the `Anthropic` provider type. To use another provider, change `03-agent-provider.yaml` and the secret entry to match the [LLMProvider API](https://github.com/openshift/lightspeed-agentic-operator/blob/main/config/crd/bases/agentic.openshift.io_llmproviders.yaml).
- `envsubst` on your workstation.

Run the commands from `tutorials/lightspeed`. Download the files for this tutorial from this page: [openshift-v5-lightspeed.tar.gz](../../../openshift-v5-lightspeed.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Store the agent's model key

Create a secret in `openshift-lightspeed` with the key in the entry `ANTHROPIC_API_KEY`. Reading the key with `read -rs` keeps it out of your shell history and off the screen.

```sh
read -rs ANTHROPIC_API_KEY; echo
oc create secret generic agent-llm-credentials -n openshift-lightspeed --from-literal=ANTHROPIC_API_KEY="$ANTHROPIC_API_KEY"
unset ANTHROPIC_API_KEY
```

```text
secret/agent-llm-credentials created
```

Look at the output: the cluster reports that the secret was created. For the `Anthropic` provider type the secret must hold the entry `ANTHROPIC_API_KEY` ([LLMProvider API](https://github.com/openshift/lightspeed-agentic-operator/blob/main/config/crd/bases/agentic.openshift.io_llmproviders.yaml)).

<!-- ev: agent-secret-key -->

## Step 2: Define the provider, the agent and the approval policy

Set the model name, then apply the manifest. It creates an `LLMProvider`, an `Agent` named `default` (the operator uses it when a stage names no agent), and an `ApprovalPolicy` named `cluster` that makes all three stages manual. Then turn the agent system on with an `AgenticOLSConfig`.

```sh
export AGENT_MODEL=claude-sonnet-5-5
envsubst < 03-agent-provider.yaml | oc apply -f -
oc apply -f 04-agentic-config.yaml
oc get agenticolsconfig,approvalpolicy,agent,llmprovider
```

```text
llmprovider.agentic.openshift.io/agent-llm created
agent.agentic.openshift.io/default created
approvalpolicy.agentic.openshift.io/cluster created
agenticolsconfig.agentic.openshift.io/cluster created
NAME                                            SUSPENDED   AGE
agenticolsconfig.agentic.openshift.io/cluster   false       1s

NAME                                          AGE
approvalpolicy.agentic.openshift.io/cluster   1s

NAME                                 LLM         MODEL               AGE
agent.agentic.openshift.io/default   agent-llm   claude-sonnet-5-5   1s

NAME                                         TYPE        AGE
llmprovider.agentic.openshift.io/agent-llm   Anthropic   1s
```

Look at the list: each resource is there, and the `SUSPENDED` column of `agenticolsconfig/cluster` shows `false`. The `AgenticOLSConfig` is a switch for the whole system; setting `spec.suspended` to `true` stops all runs.

Reload the console. A navigation section named **Agentic Runs** appears, with the link **Agentic runs**.

<!-- ev: approval-defaults -->
<!-- ev: suspend-switch -->

## Step 3: Create the fault

Apply a namespace with a deployment whose container reads the setting `mode` from a config map. The config map holds the key `Mode`, with a capital M, so the pod cannot start.

```sh
oc apply -f 05-fault.yaml
oc get pods -n lightspeed-demo
oc get events -n lightspeed-demo --field-selector reason=Failed
```

```text
namespace/lightspeed-demo created
configmap/web-settings created
deployment.apps/web created
NAME                   READY   STATUS              RESTARTS   AGE
web-7b44b96bff-5c7sg   0/1     ContainerCreating   0          2s
No resources found in lightspeed-demo namespace.

(about 20 seconds later)
NAME                   READY   STATUS                       RESTARTS   AGE
web-7b44b96bff-5c7sg   0/1     CreateContainerConfigError   0          25s
LAST SEEN   TYPE      REASON   OBJECT                     MESSAGE
1s          Warning   Failed   pod/web-7b44b96bff-5c7sg   Error: couldn't find key mode in ConfigMap lightspeed-demo/web-settings
```

Right after the apply the pod shows `ContainerCreating` and there is no event yet. Wait about 20 seconds and run the last two commands again. The pod's status is then `CreateContainerConfigError`, and the event reads `couldn't find key mode in ConfigMap lightspeed-demo/web-settings`. This is the fault the agent has to find.

## Step 4: Give the agent its permissions

The operator does not create two sets of permissions that the agent needs ([agentic operator RBAC model](https://github.com/openshift/lightspeed-agentic-operator/blob/main/docs/rbac.md)). Without them, a run fails as soon as you approve the analysis, with `no ClusterRoleBinding found with subject openshift-lightspeed/lightspeed-agent`.

- **Read access** for the pods that run each stage. The operator adds each stage's service account to every cluster role binding that lists the `lightspeed-agent` service account.
- **The rights to fix things.** Kubernetes lets the operator grant a stage only the rights it holds itself. The manifest gives the operator those rights in `lightspeed-demo` only, so the agent cannot change anything outside that namespace.

```sh
oc apply -f 07-agent-rbac.yaml
```

```text
clusterrole.rbac.authorization.k8s.io/lightspeed-agent-reader created
clusterrolebinding.rbac.authorization.k8s.io/lightspeed-agent-reader-binding created
clusterrole.rbac.authorization.k8s.io/lightspeed-agent-fixer created
rolebinding.rbac.authorization.k8s.io/lightspeed-agent-fixer created
```

<!-- ev: agent-rbac-prerequisites -->

## Step 5: Start a run and approve the analysis

Apply an `AgenticRun` that describes the problem in plain language, then watch it reach the analysis stage.

```sh
oc apply -f 06-agenticrun.yaml
oc get agenticrun -n openshift-lightspeed
```

```text
agenticrun.agentic.openshift.io/fix-web created
NAME      AGE
fix-web   0s
```

In the console, go to **Agentic Runs** > **Agentic runs** and select `fix-web`. The run shows `Pending` and an alert, **Waiting for approval**, because the policy makes every stage manual.

1. Select **Approve Analysis**, then select **Approve Analysis** again in the dialog that asks you to confirm.
2. Wait while the analysis runs. A sandbox pod appears in `openshift-lightspeed` for this stage.
3. Read the result: the root cause and the options the agent proposes.

![The run detail page for fix-web with the status Proposed. Under Remediation plans, two AI-generated options are listed: plan 1, marked AI recommended and Reversible, points the deployment at the existing ConfigMap key Mode; plan 2 adds a lowercase mode key to the ConfigMap. The buttons Execute remediation, Deny run and Download plan are at the bottom.](images/agent-analysis.png)

The analysis took about 60 seconds. It found that the deployment reads the config map key `mode` while the config map holds `Mode`, and that keys are case-sensitive. It offered two plans: plan 1, labelled **AI recommended** in the console, changes the deployment to read `Mode`; plan 2 adds a `mode` key to the config map. Each plan lists the permissions the agent needs to apply it, and a way to undo it.

<!-- ev: run-stages -->
<!-- ev: analysis-sandbox -->

## Step 6: Approve the fix and the verification

Nothing changes in `lightspeed-demo` until you approve the execution stage. When you do, the operator creates a temporary role from the option you chose, runs the execution stage with it, and removes the role when the stage ends.

1. Under **Remediation plans**, select **Select plan 1**, then select **Execute remediation**. Confirm in the **Execute remediation?** dialog.
2. When execution finishes, select **Approve Verification**, and confirm in its dialog.
3. Wait for the run's status to change from `Verifying` to `Completed`.

Execution took about 25 seconds: a dry run, then a patch to the deployment. The temporary role existed for about 30 seconds. Verification ran three checks in about 12 seconds, and all three passed.

![The run detail page for fix-web with the status Completed. The selected option, Point the deployment at the existing ConfigMap key Mode, is expanded and shows its root cause analysis.](images/agent-final.png)

Confirm the result with `oc`:

```sh
oc get pods -n lightspeed-demo
oc get configmap web-settings -n lightspeed-demo -o jsonpath='{.data}{"\n"}'
```

```text
NAME                   READY   STATUS    RESTARTS   AGE
web-6cf44f6fdc-bct4p   1/1     Running   0          4m11s
{"Mode":"production"}
```

The pod is `Running` and `Ready`. The config map is unchanged, because plan 1 changed the deployment instead. The run's final state shows only in the console; `oc get agenticrun` lists only its name and age. The agent does not apply a fix without your approval, and a person in `system:cluster-admins` is the only one who can give it ([approval specification](https://github.com/openshift/lightspeed-agentic-operator/blob/main/.ai/spec/what/approval.md)).

<!-- ev: fix-applied -->
<!-- ev: approver-group -->

## Clean-up

Remove the run, the fault and the agent configuration. The operator and its custom resource definitions stay; remove them with the [clean-up in part 1](README.md#clean-up).

```sh
oc delete -f 06-agenticrun.yaml
oc delete -f 07-agent-rbac.yaml
oc delete -f 05-fault.yaml
oc delete -f 04-agentic-config.yaml
envsubst < 03-agent-provider.yaml | oc delete -f -
oc delete secret agent-llm-credentials -n openshift-lightspeed
unset AGENT_MODEL
oc get agenticrun -n openshift-lightspeed; oc get ns lightspeed-demo
```

```text
agenticrun.agentic.openshift.io "fix-web" deleted from openshift-lightspeed namespace
clusterrole.rbac.authorization.k8s.io "lightspeed-agent-reader" deleted
clusterrolebinding.rbac.authorization.k8s.io "lightspeed-agent-reader-binding" deleted
clusterrole.rbac.authorization.k8s.io "lightspeed-agent-fixer" deleted
rolebinding.rbac.authorization.k8s.io "lightspeed-agent-fixer" deleted from lightspeed-demo namespace
namespace "lightspeed-demo" deleted
configmap "web-settings" deleted from lightspeed-demo namespace
deployment.apps "web" deleted from lightspeed-demo namespace
agenticolsconfig.agentic.openshift.io "cluster" deleted
llmprovider.agentic.openshift.io "agent-llm" deleted
agent.agentic.openshift.io "default" deleted
approvalpolicy.agentic.openshift.io "cluster" deleted
No resources found in openshift-lightspeed namespace.
Error from server (NotFound): namespaces "lightspeed-demo" not found
```

Look at the last two commands: they report that no run and no `lightspeed-demo` namespace remain. If the `AgenticOLSConfig` delete is refused, record the message; the agentic operator rejects deletion of a suspended config until it is safe to resume ([agentic operator README](https://github.com/openshift/lightspeed-agentic-operator/blob/main/README.md)).

To remove the `watsonx-credentials` secret and the `openshift-lightspeed` namespace too, run `oc delete namespace openshift-lightspeed`. To remove the watsonx.ai resources behind them, delete the service ID with its key, the watsonx.ai project and the service instances that you created for the tutorial.

## Next steps

- Read what the agent may do on its own: [agentic operator README](https://github.com/openshift/lightspeed-agentic-operator/blob/main/README.md) describes the `oc agentic` command line plugin, the suspend switch and the alerts adapter that starts runs from firing alerts.

## Where these come from

- LLMProvider API: [https://github.com/openshift/lightspeed-agentic-operator/blob/main/config/crd/bases/agentic.openshift.io_llmproviders.yaml](https://github.com/openshift/lightspeed-agentic-operator/blob/main/config/crd/bases/agentic.openshift.io_llmproviders.yaml)
- Agentic operator RBAC model: [https://github.com/openshift/lightspeed-agentic-operator/blob/main/docs/rbac.md](https://github.com/openshift/lightspeed-agentic-operator/blob/main/docs/rbac.md)
- Agentic operator approval specification: [https://github.com/openshift/lightspeed-agentic-operator/blob/main/.ai/spec/what/approval.md](https://github.com/openshift/lightspeed-agentic-operator/blob/main/.ai/spec/what/approval.md)
- Agentic operator README: [https://github.com/openshift/lightspeed-agentic-operator/blob/main/README.md](https://github.com/openshift/lightspeed-agentic-operator/blob/main/README.md)
