extends SceneTree
## Helper process for the kill test in test_install.gd: installs one package
## with the Windows adapter (pure Godot, so it runs anywhere) and is killed
## by the test while it is still extracting.
##
##   godot --headless --path launcher --script res://tests/install_child.gd -- \
##       <root> <zip> <version> <sha256> <size>


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 5:
		print("install_child: expected <root> <zip> <version> <sha256> <size>")
		quit(2)
		return
	var installer := Installer.new(args[0], WindowsAdapter.new())
	var error := installer.install(args[1], args[2], args[3], args[4].to_int())
	print("install_child: finished: \"%s\"" % error)
	quit(0 if error.is_empty() else 1)
