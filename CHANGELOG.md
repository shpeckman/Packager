# Changelog

All notable changes to this project are documented in this file.

## [0.18.0] - 2026-12-29

### Added

- add monorepo workspaces and path-aware push rules

## [0.17.0] - 2026-12-28

### Added

- run commands with stored secrets

## [0.16.0] - 2026-12-28

### Added

- store secrets for local runs and start releases

## [0.15.0] - 2026-12-27

### Added

- add user configuration and pre-commit commands
- plugin: support user configuration and pre-commit hooks

## [0.14.1] - 2026-12-27

### Fixed

- open the panel and stop runs while the agent works

## [0.14.0] - 2026-12-27

### Added

- expand the plugin panel and add hook show

## [0.13.0] - 2026-12-27

### Added

- add push rules, workflow inputs, merge and installer upgrades

## [0.12.0] - 2026-12-26

### Added

- add agent plugin for claude code and pi
- offer agent plugins in the installer

## [0.11.0] - 2026-12-26

### Added

- add self-hosted runner and container steps

## [0.10.0] - 2026-12-24

### Added

- support gitlab and tangled

## [0.9.1] - 2026-12-24

### Fixed

- name missing tar or gzip in installers

## [0.9.0] - 2026-12-24

### Added

- generate a curl installer for packages

## [0.8.0] - 2026-12-24

### Breaking

- stop the installer before it replaces existing files

### Added

- map documents to share/doc in init
- run workflows on a schedule with systemd timers
- build separate packages per platform
- cache directories between clean workflow runs

## [0.7.1] - 2026-12-24

### Fixed

- require Crystal 1.16 for correct excludes
- install Packager's documents under share/doc

## [0.7.0] - 2026-12-24

### Added

- extend workflows into a local CI engine

## [0.6.1] - 2026-12-24

### Fixed

- build the binary before packaging

## [0.6.0] - 2026-12-24

### Added

- add ci and check commands with json build output
- add named workflows and run command

## [0.5.0] - 2026-12-24

### Added

- harden builds and add verification options

## [0.4.1] - 2026-12-21

### Fixed

- isolate Crystal cache by release version

## [0.4.0] - 2026-12-21

### Added

- add embedded skill command

## [0.3.1] - 2026-12-21

### Fixed

- embed release version from shard manifest

## [0.3.0] - 2026-12-21

### Added

- support YAML package manifests

## [0.2.0] - 2026-12-21

### Added

- add packaging lifecycle actions
