# Changelog

Semantic versioning: MAJOR for a change an existing deployment has to follow, MINOR for something new, PATCH
for a fix. The number is in `VERSION`.

## 0.1.0 (2026-12-11)

### Added
- First version: a provider for ASRock Rack boards whose BMC has the newer AMI web interface
  (`POST /api/session`). Virtual media goes through the BMC's Remote Media settings
  (`/api/settings/media/...`); power and boot override are the IPMI scripts of fakefish-ipmi, which the image
  is built `FROM`.
- `tests/fake-ami.py` and `tests/run.sh`: the virtual-media scripts against a stand-in BMC (`make test`).
