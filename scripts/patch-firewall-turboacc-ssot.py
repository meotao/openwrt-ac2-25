#!/usr/bin/env python3
"""
[INPUT]: 接收 feeds/luci/applications/luci-app-firewall 根目录路径（调用前需已完成 feeds update）
[OUTPUT]: 将 LuCI 防火墙 zones.js 中的 FullCone NAT 与 Routing/NAT Offloading 控件转为只读展示并指向「网络 → Turbo ACC」唯一配置源，阻断双处编辑引发的重载覆盖与误开硬件流卸载
[POS]: openwrt-ac2-25/scripts/ 的 TurboACC / Firewall 配置单一真相源修补器，由 patch-feeds.sh 在 TurboACC 启用时调用
[PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
"""

import sys
from pathlib import Path

OLD_FULLCONE_BLOCK = """\t\tif (L.hasSystemFeature('fullcone')) {
\t\t\to = s.option(form.Flag, 'fullcone', _('Enable FullCone NAT'));
\t\t\tif (fw4)
\t\t\t\to = s.option(form.Flag, 'fullcone6', _('Enable FullCone NAT6'));
\t\t}"""

NEW_FULLCONE_BLOCK = """\t\tif (L.hasSystemFeature('fullcone')) {
\t\t\tconst turboNote = '已由「网络 → Turbo ACC」统一接管，本页仅只读展示当前生效值（避免重载覆盖）';
\t\t\to = s.option(form.Flag, 'fullcone', _('Enable FullCone NAT'), turboNote);
\t\t\to.readonly = true;
\t\t\to.write = function() {};
\t\t\to.remove = function() {};
\t\t\tif (fw4) {
\t\t\t\to = s.option(form.Flag, 'fullcone6', _('Enable FullCone NAT6'), turboNote);
\t\t\t\to.readonly = true;
\t\t\t\to.write = function() {};
\t\t\t\to.remove = function() {};
\t\t\t}
\t\t}"""

OLD_OFFLOAD_BLOCK = """\t\tif (L.hasSystemFeature('offloading')) {
\t\t\ts = m.section(form.TypedSection, 'defaults', _('Routing/NAT Offloading'),
\t\t\t\t_('Not fully compatible with QoS/SQM.'));

\t\t\ts.anonymous = true;
\t\t\ts.addremove = false;

\t\t\to = s.option(form.RichListValue, "offloading_type", _("Flow offloading type"));
\t\t\to.value('0', _("None"));
\t\t\to.value('1', _("Software flow offloading"), _('Software based offloading for routing/NAT.'));
\t\t\to.value('2', _("Hardware flow offloading"), _('Hardware based offloading for routing with/without NAT.') + ' ' + _(' Requires hardware NAT support.'));
\t\t\to.optional = false;
\t\t\to.load = function (section_id) {
\t\t\t\tconst flow_offloading = uci.get('firewall', section_id, 'flow_offloading');
\t\t\t\tconst flow_offloading_hw = uci.get('firewall', section_id, 'flow_offloading_hw');
\t\t\t\treturn (flow_offloading === '1')
\t\t\t\t\t? (flow_offloading_hw === '1' ? '2' : '1')
\t\t\t\t\t: '0';
\t\t\t};
\t\t\to.write = function(section_id, value) {
\t\t\t\tuci.set('firewall', section_id, 'flow_offloading', value === '0' ? null : '1');
\t\t\t\tuci.set('firewall', section_id, 'flow_offloading_hw', value === '2' ? '1' : null);
\t\t\t};
\t\t}"""

NEW_OFFLOAD_BLOCK = """\t\tif (L.hasSystemFeature('offloading')) {
\t\t\ts = m.section(form.TypedSection, 'defaults', _('Routing/NAT Offloading'),
\t\t\t\t'已由「网络 → Turbo ACC」统一接管，本页仅只读展示当前生效值。与透明代理（OpenSurge / OpenClash 等 TPROXY）共存时请保持关闭硬件流卸载。');

\t\t\ts.anonymous = true;
\t\t\ts.addremove = false;

\t\t\to = s.option(form.RichListValue, "offloading_type", _("Flow offloading type"));
\t\t\to.value('0', _("None"));
\t\t\to.value('1', _("Software flow offloading"), _('Software based offloading for routing/NAT.'));
\t\t\to.value('2', _("Hardware flow offloading"), _('Hardware based offloading for routing with/without NAT.') + ' ' + _(' Requires hardware NAT support.'));
\t\t\to.optional = false;
\t\t\to.readonly = true;
\t\t\to.load = function (section_id) {
\t\t\t\tconst flow_offloading = uci.get('firewall', section_id, 'flow_offloading');
\t\t\t\tconst flow_offloading_hw = uci.get('firewall', section_id, 'flow_offloading_hw');
\t\t\t\treturn (flow_offloading === '1')
\t\t\t\t\t? (flow_offloading_hw === '1' ? '2' : '1')
\t\t\t\t\t: '0';
\t\t\t};
\t\t\to.write = function() {};
\t\t\to.remove = function() {};
\t\t}"""


def apply_exact_patch(path: Path, old: str, new: str, label: str) -> None:
    text = path.read_text(encoding="utf-8")
    if new in text:
        print(f"  [{label}] already patched: {path}")
        return
    if old not in text:
        raise SystemExit(f"ERROR: {path} 未命中预期 {label} 锚点，拒绝静默跳过")
    path.write_text(text.replace(old, new, 1), encoding="utf-8")
    print(f"  [{label}] patched: {path}")


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("Usage: patch-firewall-turboacc-ssot.py <luci-app-firewall-dir>")
    fw_dir = Path(sys.argv[1])
    zones = fw_dir / "htdocs" / "luci-static" / "resources" / "view" / "firewall" / "zones.js"
    if not zones.is_file():
        raise SystemExit(f"ERROR: 未找到 {zones}")
    apply_exact_patch(zones, OLD_FULLCONE_BLOCK, NEW_FULLCONE_BLOCK, "firewall/zones-fullcone-readonly")
    apply_exact_patch(zones, OLD_OFFLOAD_BLOCK, NEW_OFFLOAD_BLOCK, "firewall/zones-offloading-readonly")
    print("✓ luci-app-firewall 已收口为 Turbo ACC 单一真相源（只读展示）")


if __name__ == "__main__":
    main()
