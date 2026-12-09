extends LocalTest
## The voice chat UI: the Voice page of the pause menu (every control writes
## and shows its Settings value, push-to-talk key capture, input devices incl.
## a missing one, the live meter and monitoring, mic mute, the players list)
## with no voice chat, with an unavailable one and with a test double; saving
## when the menu closes; the HUD's microphone indicator in every state; and
## the page inside a real session, driven by key events through Main.

## Not LocalTest.TEST_PORT: other test runs may use that one meanwhile.
const PORT := 7861
const PAUSE_MENU_SCENE := "res://game/ui/pause_menu.tscn"
const HUD_SCENE := "res://game/ui/hud.tscn"
## A key no gameplay action uses.
const FREE_KEY := KEY_B


## Stands in for the real VoiceClient: records what the UI asks of it and
## reports whatever the test sets. Never added to the tree.
class FakeVoice extends VoiceClient:
	var available := true
	var reason := ""
	var transmitting := false
	var mic_muted := false
	var input_level := 0.0
	var activation_level := 0.1
	var monitoring := false
	var monitoring_calls := 0
	var speaking: Dictionary[int, bool] = {}
	var muted_peers: Dictionary[int, bool] = {}
	var volumes: Dictionary[int, float] = {}

	func setup(_service: VoiceService) -> void:
		pass

	func is_available() -> bool:
		return available

	func get_unavailable_reason() -> String:
		return reason

	func is_transmitting() -> bool:
		return transmitting

	func is_mic_muted() -> bool:
		return mic_muted

	func set_mic_muted(muted: bool) -> void:
		mic_muted = muted
		state_changed.emit()

	func get_input_level() -> float:
		return input_level

	func get_activation_level() -> float:
		return activation_level

	func set_monitoring(enabled: bool) -> void:
		monitoring = enabled
		monitoring_calls += 1

	func is_peer_speaking(peer_id: int) -> bool:
		return speaking.get(peer_id, false)

	func is_peer_muted(peer_id: int) -> bool:
		return muted_peers.get(peer_id, false)

	func set_peer_muted(peer_id: int, muted: bool) -> void:
		muted_peers[peer_id] = muted

	func get_peer_volume(peer_id: int) -> float:
		return volumes.get(peer_id, 1.0)

	func set_peer_volume(peer_id: int, volume: float) -> void:
		volumes[peer_id] = clampf(volume, 0.0, 2.0)

	## Test helpers: change state the way the real client would report it.
	func set_state(now_available: bool, why := "", now_transmitting := false) -> void:
		available = now_available
		reason = why
		transmitting = now_transmitting
		state_changed.emit()

	func set_speaking(peer_id: int, on: bool) -> void:
		speaking[peer_id] = on
		speaking_changed.emit(peer_id, on)


func module_name() -> String:
	return "voice_ui"


func run() -> void:
	Settings.reset()
	await _test_page_without_voice()
	await _test_controls()
	await _test_key_capture()
	await _test_devices()
	await _test_with_voice()
	await _test_players()
	await _test_saved_on_close()
	await _test_hud()
	await _test_in_session()
	Settings.reset()


# --- Pause menu on its own ------------------------------------------------------

func _test_page_without_voice() -> void:
	print("Voice page: opening, closing, no voice chat")
	var menu := await _open_menu(null)
	var page := menu.get_voice_page()
	check(not menu.is_voice_page_open() and (menu.get_node("%Rows") as Control).visible,
			"the menu opens on its main page")
	check((menu.get_node("%VoiceButton") as Button).text.begins_with("Voice chat"), "the main page has a Voice chat button")
	(menu.get_node("%VoiceButton") as Button).emit_signal("pressed")
	await get_tree().process_frame
	check(menu.is_voice_page_open() and not (menu.get_node("%Rows") as Control).visible,
			"the Voice chat button swaps in the Voice page")
	check((page.get_node("%EnabledCheck") as Control).has_focus(), "the first control has the keyboard")
	check(_label(page, "%Status").visible and _label(page, "%Status").text == VoiceSettings.NO_SESSION_TEXT,
			"without voice chat the page says it starts in a session")
	check(not (page.get_node("%EnabledCheck") as Button).disabled and (page.get_node("%GainSlider") as HSlider).editable,
			"the preferences stay editable")
	check((page.get_node("%MuteCheck") as Button).disabled, "mic mute is off without a voice chat")
	check(_label(page, "%NoPlayers").visible, "alone: \"%s\"" % _label(page, "%NoPlayers").text)
	var scroll := page.get_node("%Scroll") as ScrollContainer
	check(scroll.horizontal_scroll_mode == ScrollContainer.SCROLL_MODE_DISABLED and scroll.custom_minimum_size.y > 0,
			"the page scrolls vertically when tall")
	(page.get_node("%BackButton") as Button).emit_signal("pressed")
	await get_tree().process_frame
	check(not menu.is_voice_page_open() and (menu.get_node("%VoiceButton") as Control).has_focus(),
			"Back returns to the main page, focus on Voice chat")
	menu.open_voice_page()
	await _tap(KEY_ESCAPE)
	check(not menu.is_voice_page_open() and is_instance_valid(menu) and menu.is_inside_tree(),
			"Esc on the Voice page goes back to the main page")
	await _close_menu(menu)


func _test_controls() -> void:
	print("Voice page: every control writes and shows its setting")
	Settings.reset()
	var menu := await _open_menu(null)
	menu.open_voice_page()
	var page := menu.get_voice_page()
	var enabled := page.get_node("%EnabledCheck") as CheckButton
	var mode := page.get_node("%ModeOption") as OptionButton
	var gain := page.get_node("%GainSlider") as HSlider
	var sensitivity := page.get_node("%SensitivitySlider") as HSlider
	var volume := page.get_node("%VoiceVolumeSlider") as HSlider
	var key_button := page.get_node("%KeyButton") as Button

	check(enabled.button_pressed and mode.get_selected_id() == Settings.VoiceMode.PUSH_TO_TALK
			and key_button.text == "V" and is_equal_approx(gain.value, 1.0)
			and is_equal_approx(sensitivity.value, 0.6) and is_equal_approx(volume.value, 1.0),
			"the controls show the defaults (on, push-to-talk, V, 100%, 60%, 100%)")
	check(not key_button.disabled and not sensitivity.editable, "push-to-talk: key editable, sensitivity not")

	enabled.button_pressed = false
	check(not Settings.voice_enabled, "the switch turns voice chat off")
	check(_label(page, "%Status").text == VoiceSettings.VOICE_OFF_TEXT, "and the page says so")
	enabled.button_pressed = true
	check(Settings.voice_enabled, "and on again")

	mode.select(1)
	mode.item_selected.emit(1)
	check(Settings.voice_mode == Settings.VoiceMode.OPEN_MIC, "Activation: Open mic sets open-mic mode")
	check(key_button.disabled and sensitivity.editable, "open mic: key disabled, sensitivity editable")

	gain.value = 1.5
	check(is_equal_approx(Settings.mic_gain, 1.5) and _label(page, "%GainValue").text == "150%",
			"input level slider sets mic gain (150%)")
	gain.value = 5.0
	check(is_equal_approx(Settings.mic_gain, Settings.MAX_MIC_GAIN), "mic gain stops at its maximum")
	sensitivity.value = 0.25
	check(is_equal_approx(Settings.voice_activation_sensitivity, 0.25) and _label(page, "%SensitivityValue").text == "25%",
			"sensitivity slider sets open-mic sensitivity (25%)")
	volume.value = 0.4
	var bus := AudioServer.get_bus_index(AudioBuses.VOICE)
	check(is_equal_approx(Settings.voice_volume, 0.4) and _label(page, "%VoiceVolumeValue").text == "40%"
			and is_equal_approx(AudioServer.get_bus_volume_db(bus), linear_to_db(0.4)),
			"voice volume slider sets the Voice bus (40%)")

	# Changes made elsewhere (e.g. a chat command) show at once.
	Settings.voice_mode = Settings.VoiceMode.PUSH_TO_TALK
	Settings.mic_gain = 0.5
	Settings.voice_enabled = false
	check(mode.get_selected_id() == Settings.VoiceMode.PUSH_TO_TALK and is_equal_approx(gain.value, 0.5)
			and _label(page, "%GainValue").text == "50%" and not enabled.button_pressed,
			"the controls follow Settings changed elsewhere")
	await _close_menu(menu)
	Settings.reset()


func _test_key_capture() -> void:
	print("Voice page: push-to-talk key")
	var menu := await _open_menu(null)
	menu.open_voice_page()
	var page := menu.get_voice_page()
	var key_button := page.get_node("%KeyButton") as Button
	key_button.emit_signal("pressed")
	check(page.is_capturing_key() and key_button.text == VoiceSettings.CAPTURE_TEXT,
			"clicking the key button waits for a key")
	check(_label(page, "%KeyMessage").visible, "and says how (\"%s\")" % _label(page, "%KeyMessage").text)
	await _tap(KEY_W)
	check(page.is_capturing_key() and Settings.push_to_talk_keycode == Settings.DEFAULT_PUSH_TO_TALK_KEY,
			"W (walking) is refused, still waiting")
	check(_label(page, "%KeyMessage").text.contains("W"), "with a message naming it")
	await _tap(KEY_ESCAPE)
	check(not page.is_capturing_key() and key_button.text == "V" and Settings.push_to_talk_keycode == KEY_V,
			"Esc cancels: still V")
	check(menu.is_voice_page_open(), "that Esc didn't leave the Voice page")
	check(not _label(page, "%KeyMessage").visible, "the message is gone")

	key_button.emit_signal("pressed")
	await _tap(FREE_KEY)
	check(not page.is_capturing_key() and Settings.push_to_talk_keycode == FREE_KEY,
			"a free key (B) becomes the push-to-talk key")
	check(key_button.text == "B", "the button shows B")
	var event := InputMap.action_get_events(Settings.PUSH_TO_TALK_ACTION)[0] as InputEventKey
	check(event.physical_keycode == FREE_KEY, "the push_to_talk action is on B")

	key_button.emit_signal("pressed")
	key_button.emit_signal("pressed")
	check(not page.is_capturing_key() and key_button.text == "B", "a second click cancels too")
	key_button.emit_signal("pressed")
	Settings.voice_mode = Settings.VoiceMode.OPEN_MIC
	check(not page.is_capturing_key() and key_button.disabled, "switching to open mic stops waiting")
	await _close_menu(menu)
	Settings.reset()


func _test_devices() -> void:
	print("Voice page: input devices")
	var devices := AudioServer.get_input_device_list()
	Settings.voice_input_device = "Imaginary Mic"
	var menu := await _open_menu(null)
	menu.open_voice_page()
	var page := menu.get_voice_page()
	var option := page.get_node("%DeviceOption") as OptionButton
	var texts: Array[String] = []
	for i in option.item_count:
		texts.append(option.get_item_text(i))
	check(option.item_count == devices.size() + (0 if Settings.DEFAULT_INPUT_DEVICE in devices else 1) + 1,
			"every input device is listed, plus the saved one (%s)" % str(texts))
	check(option.get_item_text(option.selected) == "Imaginary Mic" + VoiceSettings.MISSING_DEVICE_SUFFIX,
			"the saved device is selected, marked as not connected")
	check(_label(page, "%DeviceNote").visible, "with a note that the default is used")
	check(Settings.voice_input_device == "Imaginary Mic", "and the saved choice is kept")
	check(texts[0] == VoiceSettings.DEFAULT_DEVICE_TEXT, "the default device comes first as \"%s\"" % texts[0])
	option.select(0)
	option.item_selected.emit(0)
	check(Settings.voice_input_device == Settings.DEFAULT_INPUT_DEVICE, "picking the default saves it")
	check(not _label(page, "%DeviceNote").visible and option.item_count == texts.size() - 1,
			"the missing device and its note are gone")
	Settings.voice_input_device = "Imaginary Mic"
	check(option.get_item_text(option.selected).ends_with(VoiceSettings.MISSING_DEVICE_SUFFIX),
			"a device set elsewhere shows at once")
	await _close_menu(menu)
	Settings.reset()


func _test_with_voice() -> void:
	print("Voice page: with a voice chat (test double)")
	var voice := FakeVoice.new()
	var menu := await _open_menu(voice)
	var page := menu.get_voice_page()
	check(not voice.monitoring, "the microphone isn't monitored on the main page")
	menu.open_voice_page()
	await get_tree().process_frame
	check(voice.monitoring, "opening the Voice page starts monitoring the microphone")
	check(not _label(page, "%Status").visible, "available: no status line")

	var meter := page.get_node("%LevelMeter") as VoiceLevelMeter
	voice.input_level = 0.5
	await get_tree().process_frame
	await get_tree().process_frame
	check(is_equal_approx(meter.get_shown_level(), VoiceLevelMeter.position_of(0.5)),
			"the meter shows the input level (%.2f)" % meter.get_shown_level())
	check(meter.get_mark() < 0.0, "push-to-talk: no open-mic mark")
	Settings.voice_mode = Settings.VoiceMode.OPEN_MIC
	voice.activation_level = 0.05
	await get_tree().process_frame
	await get_tree().process_frame
	check(is_equal_approx(meter.get_mark(), VoiceLevelMeter.position_of(0.05)), "open mic: the mark sits at the activation level")
	voice.input_level = 0.0
	await seconds(0.3)
	check(meter.get_shown_level() < VoiceLevelMeter.position_of(0.5), "the bar falls back when it gets quiet")
	check(VoiceLevelMeter.position_of(1.0) == 1.0 and VoiceLevelMeter.position_of(0.0) == 0.0
			and VoiceLevelMeter.position_of(0.001) == 0.0, "meter scale: 0 dB full, -60 dB and below empty")

	var mute := page.get_node("%MuteCheck") as CheckButton
	check(not mute.disabled and not mute.button_pressed, "mic mute is available and off")
	mute.button_pressed = true
	check(voice.mic_muted, "the switch mutes the microphone")
	voice.set_mic_muted(false)
	check(not mute.button_pressed, "and follows the voice chat (e.g. a chat command)")

	voice.set_state(false, "No microphone found.")
	check(_label(page, "%Status").visible and _label(page, "%Status").text == "No microphone found.",
			"unavailable: the reason is shown")
	var gain := page.get_node("%GainSlider") as HSlider
	gain.value = 1.25
	check(is_equal_approx(Settings.mic_gain, 1.25), "and the preferences stay editable")
	await get_tree().process_frame
	await get_tree().process_frame
	check(meter.get_shown_level() == 0.0, "the meter is empty while unavailable")
	voice.set_state(true)

	menu.show_main_page()
	check(not voice.monitoring, "back on the main page monitoring stops")
	menu.open_voice_page()
	check(voice.monitoring, "and starts again on reopening")
	var calls := voice.monitoring_calls
	await _close_menu(menu)
	check(not voice.monitoring and voice.monitoring_calls == calls + 1, "closing the menu stops it")

	# A voice chat that disappears (world unloaded) leaves the page working.
	menu = await _open_menu(voice)
	menu.open_voice_page()
	voice.free()
	await get_tree().process_frame
	menu.show_main_page()
	menu.open_voice_page()
	await get_tree().process_frame
	check(menu.is_voice_page_open() and menu.get_voice_page().get_voice() == null
			and _label(menu.get_voice_page(), "%Status").text == VoiceSettings.NO_SESSION_TEXT,
			"a freed voice chat leaves the page working, as without one")
	await _close_menu(menu)
	Settings.reset()


func _test_players() -> void:
	print("Voice page: players in the session")
	check(Network.host(PORT, "Tester") == OK, "hosting on port %d" % PORT)
	var voice := FakeVoice.new()
	var menu := await _open_menu(voice)
	menu.open_voice_page()
	var page := menu.get_voice_page()
	check(page.get_peer_row(1) == null and _label(page, "%NoPlayers").visible, "alone: no row for yourself, empty text")

	_join_fake(5, "Alice")
	_join_fake(9, "Bob")
	var alice := page.get_peer_row(5)
	check(alice != null and page.get_peer_row(9) != null and not _label(page, "%NoPlayers").visible,
			"a row per other player as they join")
	check(alice.name_label.text == "Alice" and is_equal_approx(alice.volume.value, 1.0)
			and alice.volume_value.text == "100%" and not alice.mute.button_pressed,
			"Alice: name, volume 100%, not muted")
	alice.mute.button_pressed = true
	check(voice.is_peer_muted(5) and not voice.is_peer_muted(9), "Mute mutes Alice only")
	alice.volume.value = 1.5
	check(is_equal_approx(voice.get_peer_volume(5), 1.5) and alice.volume_value.text == "150%",
			"her volume slider sets 150%")
	alice.volume.value = 3.0
	check(is_equal_approx(voice.get_peer_volume(5), 2.0), "per-player volume stops at 200%")
	check(not alice.is_showing_speaking(), "not speaking")
	voice.set_speaking(5, true)
	check(alice.is_showing_speaking() and not page.get_peer_row(9).is_showing_speaking(), "her dot lights up while she talks")
	voice.set_speaking(5, false)
	check(not alice.is_showing_speaking(), "and goes out")

	Network._roster.erase(5)
	Network.player_left.emit(5)
	check(page.get_peer_row(5) == null and page.get_peer_row(9) != null, "her row goes when she leaves")
	# Reopening keeps what was set (it lives in the voice chat).
	_join_fake(5, "Alice")
	menu.show_main_page()
	menu.open_voice_page()
	alice = page.get_peer_row(5)
	check(alice.mute.button_pressed and is_equal_approx(alice.volume.value, 2.0), "rows show the voice chat's mute and volume")
	await _close_menu(menu)
	voice.free()
	Network.leave()
	if Network.is_closing():
		await Network.transport_closed


func _test_saved_on_close() -> void:
	print("Voice settings saved when the menu closes")
	Settings.reset()
	var menu := await _open_menu(null)
	menu.open_voice_page()
	var page := menu.get_voice_page()
	(page.get_node("%KeyButton") as Button).emit_signal("pressed")
	await _tap(FREE_KEY)
	(page.get_node("%EnabledCheck") as CheckButton).button_pressed = false
	(page.get_node("%ModeOption") as OptionButton).item_selected.emit(1)
	(page.get_node("%GainSlider") as HSlider).value = 0.75
	(page.get_node("%SensitivitySlider") as HSlider).value = 0.3
	(page.get_node("%VoiceVolumeSlider") as HSlider).value = 0.5
	Settings.voice_input_device = "Imaginary Mic"
	check(Settings.path != Settings.PATH, "the test writes its own settings file (%s)" % Settings.path)
	await _close_menu(menu)
	var file := ConfigFile.new()
	check(file.load(Settings.path) == OK, "the menu saved the settings")
	check(file.get_value("voice", "enabled", true) == false and file.get_value("voice", "mode", "") == "open_mic"
			and file.get_value("voice", "push_to_talk_key", "") == "B"
			and file.get_value("voice", "input_device", "") == "Imaginary Mic"
			and is_equal_approx(file.get_value("voice", "mic_gain", 0.0), 0.75)
			and is_equal_approx(file.get_value("voice", "activation_sensitivity", 0.0), 0.3)
			and is_equal_approx(file.get_value("voice", "volume", 0.0), 0.5),
			"[voice] has every value set on the page")
	Settings.reset()
	Settings.load_from_disk()
	check(not Settings.voice_enabled and Settings.push_to_talk_keycode == FREE_KEY
			and Settings.voice_input_device == "Imaginary Mic", "and they load back")
	Settings.reset()


# --- HUD ------------------------------------------------------------------------

func _test_hud() -> void:
	print("HUD microphone indicator")
	Settings.reset()
	var hud := (load(HUD_SCENE) as PackedScene).instantiate() as Hud
	add_child(hud)
	hud.visible = true
	await get_tree().process_frame
	check(hud.get_voice_state_text() == "", "no voice chat: nothing shown")
	var voice := FakeVoice.new()
	hud.bind_voice(voice)
	check(hud.get_voice_state_text() == "PUSH V TO TALK", "push-to-talk idle: \"%s\"" % hud.get_voice_state_text())
	Settings.push_to_talk_keycode = FREE_KEY
	check(hud.get_voice_state_text() == "PUSH B TO TALK", "follows the key: \"%s\"" % hud.get_voice_state_text())
	voice.set_state(true, "", true)
	check(hud.get_voice_state_text() == Hud.TALKING_TEXT and hud.is_showing_talking(), "transmitting: highlighted TALKING")
	var label := hud.get_node("VoiceState/MicState") as Label
	check(label.label_settings == hud.talking_voice_text, "in the warm talking style")
	voice.set_state(true)
	check(hud.get_voice_state_text() == "PUSH B TO TALK" and not hud.is_showing_talking()
			and label.label_settings == hud.idle_voice_text, "back to idle when it stops")
	Settings.voice_mode = Settings.VoiceMode.OPEN_MIC
	check(hud.get_voice_state_text() == Hud.OPEN_MIC_TEXT, "open mic idle: OPEN MIC")
	voice.set_mic_muted(true)
	check(hud.get_voice_state_text() == Hud.MIC_MUTED_TEXT and label.label_settings == hud.muted_voice_text,
			"mic muted: MIC MUTED")
	voice.set_mic_muted(false)
	voice.set_state(false, "No microphone found.")
	check(hud.get_voice_state_text() == "No microphone found.", "unavailable: the reason")
	voice.set_state(false, "x".repeat(200))
	check(hud.get_voice_state_text().length() == Hud.MAX_REASON_LENGTH, "a long reason is cut short")
	Settings.voice_enabled = false
	check(hud.get_voice_state_text() == Hud.VOICE_OFF_TEXT, "voice off: VOICE OFF")
	Settings.voice_enabled = true

	# Place: top right, clear of the chat box (bottom left) and the bottom-centre lines.
	voice.set_state(true, "", true)
	await get_tree().process_frame
	var box := (hud.get_node("VoiceState") as Control).get_global_rect()
	var screen := hud.get_viewport_rect().size
	var chat := Rect2(16, screen.y - 136, 460, 34)
	check(not box.intersects(chat) and not box.intersects((hud.get_node("Hint") as Control).get_global_rect())
			and not box.intersects((hud.get_node("Message") as Control).get_global_rect())
			and not box.intersects((hud.get_node("Prompt") as Control).get_global_rect()),
			"the indicator overlaps neither the chat nor the hint, message or prompt")
	check(box.end.x <= screen.x and box.position.y >= 0.0 and box.get_center().x > screen.x / 2.0,
			"it sits on screen, in the top right")
	hud.bind_voice(null)
	check(hud.get_voice_state_text() == "" and not voice.state_changed.is_connected(hud._show_voice_state),
			"unbinding hides it and stops listening")
	hud.queue_free()
	voice.free()
	Settings.reset()


# --- In a session, through Main ---------------------------------------------------

func _test_in_session() -> void:
	print("Voice page in a session (Main, key events)")
	var main := (load(MAIN_SCENE) as PackedScene).instantiate() as Main
	add_child(main)
	await get_tree().process_frame
	main._host("Tester", PORT)
	await get_tree().process_frame
	await physics_steps(30)
	var player := main.get_world().get_local_player()
	await _tap(KEY_ESCAPE)
	check(main.is_pause_menu_open(), "Esc opens the pause menu")
	var menu := _pause_menu_of(main)
	var voice := FakeVoice.new()
	menu.set_voice(voice)
	(menu.get_node("%VoiceButton") as Button).emit_signal("pressed")
	await get_tree().process_frame
	var page := menu.get_voice_page()
	check(menu.is_voice_page_open() and voice.monitoring, "Voice page open, microphone monitored")
	check(not player.get_input().enabled, "player input is off")
	var panel := menu.get_node("Center/Panel") as Control
	check(panel.get_global_rect().size.y <= menu.get_viewport_rect().size.y,
			"the Voice page fits on screen (%d px tall)" % panel.get_global_rect().size.y)

	(page.get_node("%KeyButton") as Button).emit_signal("pressed")
	await _tap(KEY_ENTER)
	check(not main.is_chat_open() and page.is_capturing_key(), "Enter while choosing a key: refused, no chat")
	await _tap(KEY_ESCAPE)
	check(main.is_pause_menu_open() and menu.is_voice_page_open() and not page.is_capturing_key(),
			"Esc while choosing a key only cancels: menu and page stay")
	await _tap(KEY_ESCAPE)
	check(main.is_pause_menu_open() and not menu.is_voice_page_open(), "Esc on the Voice page goes back to the main page")
	await _tap(KEY_ESCAPE)
	check(not main.is_pause_menu_open() and player.get_input().enabled, "Esc on the main page closes the menu, input back")
	check(not voice.monitoring, "and monitoring stopped")
	voice.free()
	await end_session(main)
	Settings.reset()


# --- Helpers --------------------------------------------------------------------

func _open_menu(voice: VoiceClient) -> PauseMenu:
	var menu := (load(PAUSE_MENU_SCENE) as PackedScene).instantiate() as PauseMenu
	add_child(menu)
	menu.set_voice(voice)
	await get_tree().process_frame
	return menu


## Like Main: removed (which saves the settings), then freed.
func _close_menu(menu: PauseMenu) -> void:
	remove_child(menu)
	menu.queue_free()
	await get_tree().process_frame


func _join_fake(peer_id: int, player_name: String) -> void:
	Network._roster[peer_id] = player_name
	Network.player_joined.emit(peer_id, player_name)


func _label(page: Node, path: String) -> Label:
	return page.get_node(path) as Label


func _pause_menu_of(main: Main) -> PauseMenu:
	for child in main.get_node("UI").get_children():
		if child is PauseMenu:
			return child
	return null


func _tap(keycode: Key) -> void:
	_key(keycode, true)
	_key(keycode, false)
	await get_tree().process_frame
	await get_tree().process_frame


func _key(keycode: Key, pressed: bool) -> void:
	var event := InputEventKey.new()
	event.keycode = keycode
	event.physical_keycode = keycode
	event.pressed = pressed
	Input.parse_input_event(event)
