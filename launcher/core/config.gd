class_name LauncherConfig
## Fixed facts about what this launcher installs and where from. The contract
## is docs/UPDATE_SYSTEM.md in the game repository.

const GAME_ID := "the-old-days"
const CHANNEL := "stable"
## Where the update server lives. Layout: <base>/<channel>/manifest.json.
const UPDATE_BASE_URL := "https://olddays-updates.berkod.dev"
const MAX_MANIFEST_BYTES := 1 << 20
const MAX_PACKAGE_BYTES := 2 << 30
const MAX_EXTRACTED_BYTES := 4 << 30
const MACOS_BUNDLE_ID := "game.theolddays.client"
const MACOS_APP_NAME := "TheOldDays.app"
const WINDOWS_EXE_NAME := "TheOldDays.exe"
const LINUX_EXE_NAME := "TheOldDays.x86_64"


static func launcher_version() -> String:
	return ProjectSettings.get_setting("application/config/version", "0.0.0")


## "windows-x86_64", "macos-arm64", "linux-x86_64", or "" on anything this
## launcher has no builds for.
static func platform_key() -> String:
	var arch := Engine.get_architecture_name()
	match OS.get_name():
		"Windows":
			return "windows-x86_64" if arch == "x86_64" else ""
		"macOS":
			return "macos-arm64" if arch == "arm64" else ""
		"Linux":
			return "linux-x86_64" if arch == "x86_64" else ""
	return ""


## The update server to use. OLDDAYS_UPDATE_URL overrides the built-in one;
## plain http:// is honoured by debug builds only (local test servers).
static func base_url() -> String:
	var override := OS.get_environment("OLDDAYS_UPDATE_URL").strip_edges()
	if is_allowed_url(override, OS.is_debug_build()):
		return override.trim_suffix("/")
	return UPDATE_BASE_URL


static func is_allowed_url(url: String, debug_build: bool) -> bool:
	return url.begins_with("https://") or (debug_build and url.begins_with("http://"))


## The key releases must be signed with. Debug builds (never release ones)
## take another from the file OLDDAYS_TEST_PUBLIC_KEY names, so tests can
## sign with a throwaway key instead of the real one.
static func public_key_pem() -> String:
	var override := OS.get_environment("OLDDAYS_TEST_PUBLIC_KEY")
	if OS.is_debug_build() and not override.is_empty():
		return FileAccess.get_file_as_string(override)
	return preload("res://core/release_key.gd").PEM


static func manifest_url() -> String:
	return "%s/%s/manifest.json" % [base_url(), CHANNEL]


## Where the game is installed: user-writable, no admin rights needed.
static func install_root() -> String:
	var override := OS.get_environment("OLDDAYS_INSTALL_ROOT").strip_edges()
	if not override.is_empty():
		return override.simplify_path()
	match OS.get_name():
		"Windows":
			return OS.get_environment("LOCALAPPDATA").path_join("TheOldDays").simplify_path()
		"Linux":
			# XDG base directories: $XDG_DATA_HOME, else ~/.local/share. A
			# relative XDG_DATA_HOME is invalid by the spec and ignored.
			var data_home := OS.get_environment("XDG_DATA_HOME").strip_edges()
			if not data_home.is_absolute_path():
				data_home = OS.get_environment("HOME").path_join(".local/share")
			return data_home.path_join("TheOldDays").simplify_path()
	return OS.get_environment("HOME").path_join("Library/Application Support/TheOldDays")
