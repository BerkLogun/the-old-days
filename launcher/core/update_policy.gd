class_name UpdatePolicy
## What the launcher offers the player, given what is installed and what the
## manifest says: the "Launcher policy" table in docs/UPDATE_SYSTEM.md, row by
## row. Pure: no files, no network, so every row is a unit test.

enum Status {
	## Nothing (usable) is installed.
	NOT_INSTALLED,
	## Installed is the manifest's version; also the answer when there is no
	## manifest to compare with (offline, no cache) and something is installed.
	UP_TO_DATE,
	## A newer version exists; the player may keep playing the old one.
	UPDATE_AVAILABLE,
	## A newer version exists and the installed one must not be played.
	UPDATE_REQUIRED,
	## This launcher is older than the release allows it to install.
	LAUNCHER_OUTDATED,
	## Installed is newer than the manifest. Never downgraded: a replayed old
	## manifest must not be able to roll players back.
	AHEAD,
}


## [param installed] is the version in current.json, "" if there is none (an
## invalid one counts as none). [param manifest] is the verified manifest,
## fresh or cached, or null when there is neither. Returns {"status": Status,
## "can_play": bool, "can_update": bool, "message": String}; can_update also
## covers the first install.
static func decide(installed: String, launcher_version: String, manifest: UpdateManifest) -> Dictionary:
	var has_install := Semver.is_valid(installed)
	if manifest == null:
		if has_install:
			return _result(Status.UP_TO_DATE, true, false,
					"Could not check for updates. You can play version %s." % installed)
		return _result(Status.NOT_INSTALLED, false, false,
				"Could not reach the update service. An internet connection is needed to install the game.")

	var is_older := has_install and Semver.compare(installed, manifest.version) < 0
	var below_minimum := has_install and Semver.compare(installed, manifest.min_game_version) < 0

	if Semver.compare(launcher_version, manifest.min_launcher_version) < 0:
		# Row 1. This launcher may not install the release, so the only
		# question left is whether what is already here may still be played.
		var blocked := below_minimum or (manifest.mandatory and is_older)
		var message := "This launcher is out of date. Download the new launcher to install the game."
		if has_install and blocked:
			message = "This launcher is out of date. Download the new launcher to update to version %s, which is needed to play." % manifest.version
		elif has_install and is_older:
			message = "This launcher is out of date. Download the new launcher to get version %s. You can still play version %s." % [manifest.version, installed]
		elif has_install:
			message = "This launcher is out of date. Download the new launcher for future updates."
		return _result(Status.LAUNCHER_OUTDATED, has_install and not blocked, false, message)

	if not has_install:
		return _result(Status.NOT_INSTALLED, false, true, "Version %s is ready to install." % manifest.version)
	match Semver.compare(installed, manifest.version):
		0:
			return _result(Status.UP_TO_DATE, true, false, "Version %s is up to date." % installed)
		1:
			return _result(Status.AHEAD, true, false,
					"Version %s is newer than the latest release (%s)." % [installed, manifest.version])
	if below_minimum or manifest.mandatory:
		return _result(Status.UPDATE_REQUIRED, false, true,
				"Version %s is needed to play. You have %s." % [manifest.version, installed])
	return _result(Status.UPDATE_AVAILABLE, true, true,
			"Version %s is available. You have %s." % [manifest.version, installed])


static func _result(status: Status, can_play: bool, can_update: bool, message: String) -> Dictionary:
	return {"status": status, "can_play": can_play, "can_update": can_update, "message": message}
