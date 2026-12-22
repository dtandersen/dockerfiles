# csi-iscsi

Kubernetes iSCSI CSI node driver (`iscsi.csi.k8s.io`) for pre-existing LUNs.
Built on the TrueCharts common library: common renders the DaemonSet
(`workload.main.type: DaemonSet`), and one custom template covers the
object common cannot express — `templates/csi-driver.yaml` (the
`CSIDriver`). Upstream
([kubernetes-csi/csi-driver-iscsi](https://github.com/kubernetes-csi/csi-driver-iscsi))
ships no Helm chart, only the node manifests this chart wraps.
`attachRequired: false` — volumes are static PVs whose `volumeAttributes`
carry `targetPortal`, `iqn`, and `lun`.

Upstream's `iscsiplugin` image only publishes a rolling `:canary` tag.
Common's image selector renders `repository:tag` with no digest field,
so deployments pin the canary by carrying the digest in the tag:
`tag: "canary@sha256:<digest>"` renders `iscsiplugin:canary@sha256:<digest>`.

The plugin execs the `iscsiadm` bundled in its own image (upstream
installs `open-iscsi` there), so there is no host `chroot` wrapper
ConfigMap as in upstream's manifests. The plugin container also mounts
the host's `/lib/modules` read-only: the image has no modules for the
host kernel, and `iscsiadm` auto-loads the `iscsi_tcp` transport via
kmod at login, which fails when the transport is not already loaded. Common quirks to expect in the
render: fixed env (`TZ`, `UMASK`, PUID group) on every container, pod
`securityContext` (`fsGroup: 0` here, to match the root-owned hostPath
dirs), and no `containerPort` for healthz — with no Service, common
renders ports only from Services, so the liveness probe uses the numeric
port `29753` directly.
