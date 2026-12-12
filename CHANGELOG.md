# Changelog

Semantic versioning: MAJOR for a change an existing deployment has to follow, MINOR for something new, PATCH
for a fix. The number is in `VERSION`.

## 0.1.1 (2026-12-12)

### Fixed
- A mount failed with "the BMC did not start ...: status 100" on a second board. Its firmware shows
  `redirection_status` 100 for about three seconds between the start request and "started"; the script took
  every status other than idle and started for a failure and stopped the CD again. It now gives up early only
  on the failures the BMC names (2 to 17) and keeps asking otherwise.
- From fakefish-ipmi 0.2.3, which the image is built on: a login the BMC refuses over IPMI is answered with
  401, not 503. These BMCs give ipmitool no reason, so a refused login looked like an unreachable BMC.

## 0.1.0 (2026-12-11)

### Added
- First version: a provider for ASRock Rack boards whose BMC has the newer AMI web interface
  (`POST /api/session`). Virtual media goes through the BMC's Remote Media settings
  (`/api/settings/media/...`); power and boot override are the IPMI scripts of fakefish-ipmi, which the image
  is built `FROM`.
- `tests/fake-ami.py` and `tests/run.sh`: the virtual-media scripts against a stand-in BMC (`make test`).
