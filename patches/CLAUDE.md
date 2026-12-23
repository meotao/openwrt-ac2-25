module: patches/
level: L2
parent: ../CLAUDE.md
members:
  fullconenat-nft/: 官方 fullconenat-nft 包的附加补丁目录，含 020-never-claim-ct-notifier-slot.patch（永不占用 ctnetlink 唯一通知槽，由 scripts/integrate-turboacc.sh 放入官方包并把 PKG_RELEASE 提升为 100）
protocol: [PROTOCOL]: 变更时更新此头部，然后检查 CLAUDE.md
