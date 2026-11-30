# Kubernetes Checks Changelog

All notable changes to this extension are listed here. The format follows
[Keep a Changelog](https://keepachangelog.com/) and the versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.0.0] - 2026-11-30

### Added

- Canary Status: each environment's Argo Rollout, analysis and recent events, refreshing while the view is open.
- Secret Last Changed: when each environment's Secret last changed, how long ago, and which manager wrote it. Only metadata is read, never the values.
- Environments, contexts, namespaces, Rollout and Secret names and canary thresholds come from a `.env` file you choose in the extension's preferences, so it works for any cluster.
