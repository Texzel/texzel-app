# Credits

Texzel app stands on the work of many people. This file thanks them. It lists what this repository uses or ships, and where each thing comes from. If we missed something, email licensing@texzel.com and we will add it.

The legal notices are in `NOTICE` and `THIRD_PARTY_NOTICES.md`. This file is the people and projects list. The licence of Texzel app is AGPL-3.0-or-later (see `LICENSE`).

## 1. The base Texzel was built on

Texzel was built and rebased on the work of Omi and of an earlier fork of Omi. They were the base. Texzel has since grown in its own direction. The earlier fork is named in the Origins line of the README, and its MIT notice is in `NOTICE`.

| Name | Licence | Link | What it is for |
|---|---|---|---|
| Omi (Based Hardware) | MIT | <https://github.com/BasedHardware/omi> | The wearable, its firmware and its app. Texzel was built and rebased on this work. The MIT notices that the law requires are in `NOTICE`. |

Thank you to the Omi authors (Based Hardware Contributors) and to the people who worked on the earlier fork. Texzel is not made by, and not endorsed by, Based Hardware.

## 2. Platforms, tools and assets that ship in the app

| Name | Licence | Link | What it is for |
|---|---|---|---|
| Flutter and Dart | BSD-3-Clause | <https://flutter.dev/> | The framework and the language that build the app. |
| Android, AndroidX and Kotlin | Apache-2.0 | <https://developer.android.com/> | The platform the app runs on, and its support libraries. |
| ONNX Runtime | MIT | <https://github.com/microsoft/onnxruntime> | Runs the speech detector inside the app. |
| Silero VAD v6.2.1 | MIT | <https://github.com/snakers4/silero-vad> | The speech detection model, bundled as `assets/models/silero_vad.onnx`. |
| Opus codec (Xiph.Org and others) | BSD-3-Clause | <https://opus-codec.org/> | The audio codec. The app gets libopus from the `opus_flutter_android` plugin. |
| Nordic Android libraries (mcumgr, BLE, DFU) | Apache-2.0, BSD-3-Clause | <https://github.com/NordicSemiconductor> | Bluetooth and firmware update. |
| Inter | OFL-1.1 | <https://github.com/rsms/inter> | Copyright 2016 The Inter Project Authors. The UI font. Shipped with `Inter-OFL.txt`. |
| Noto Sans Tamil and Noto Sans Sinhala | OFL-1.1 | <https://github.com/notofonts> | Copyright 2022 The Noto Project Authors. Fonts for scripts that Inter does not cover. The Sinhala file is renamed Texzel Sinhala and draws at 90 percent. |
| Font Awesome Free 7 | OFL-1.1 (fonts), CC-BY-4.0 (icons), MIT (code) | <https://fontawesome.com/> | Icons in the app. |
| Material Icons (Google) | Apache-2.0 | <https://fonts.google.com/icons> | Icons in the app. |

## 3. Libraries that Texzel app depends on

Every dependency from the licence audit of 26/11/2026 is here with its licence and a link. The list is made from `app/pubspec.lock` and the Gradle files.

### Dart and Flutter packages

From `pubspec.lock`.

| Package | Version | Licence | Dependency | Link |
|---|---|---|---|---|
| _fe_analyzer_shared | 85.0.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/_fe_analyzer_shared> |
| analyzer | 7.7.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/analyzer> |
| ansicolor | 2.0.3 | Apache-2.0 | transitive | <https://pub.dev/packages/ansicolor> |
| archive | 4.0.7 | MIT | direct main | <https://pub.dev/packages/archive> |
| args | 2.7.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/args> |
| async | 2.13.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/async> |
| audio_session | 0.1.25 | MIT | transitive | <https://pub.dev/packages/audio_session> |
| boolean_selector | 2.1.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/boolean_selector> |
| build | 2.5.4 | BSD-3-Clause | transitive | <https://pub.dev/packages/build> |
| build_config | 1.1.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/build_config> |
| build_daemon | 4.1.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/build_daemon> |
| build_resolvers | 2.5.4 | BSD-3-Clause | transitive | <https://pub.dev/packages/build_resolvers> |
| build_runner | 2.5.4 | BSD-3-Clause | direct dev | <https://pub.dev/packages/build_runner> |
| build_runner_core | 9.1.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/build_runner_core> |
| built_collection | 5.1.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/built_collection> |
| built_value | 8.12.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/built_value> |
| characters | 1.4.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/characters> |
| checked_yaml | 2.0.4 | BSD-3-Clause | transitive | <https://pub.dev/packages/checked_yaml> |
| clock | 1.1.2 | Apache-2.0 | transitive | <https://pub.dev/packages/clock> |
| code_builder | 4.11.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/code_builder> |
| collection | 1.19.1 | BSD-3-Clause | direct main | <https://pub.dev/packages/collection> |
| color | 3.0.0 | MIT | transitive | <https://pub.dev/packages/color> |
| connectivity_plus | 7.1.1 | BSD-3-Clause | direct main | <https://pub.dev/packages/connectivity_plus> |
| connectivity_plus_platform_interface | 2.1.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/connectivity_plus_platform_interface> |
| convert | 3.1.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/convert> |
| cross_file | 0.3.5+1 | BSD-3-Clause | transitive | <https://pub.dev/packages/cross_file> |
| crypto | 3.0.7 | BSD-3-Clause | direct main | <https://pub.dev/packages/crypto> |
| cryptography | 2.9.0 | Apache-2.0 | direct main | <https://pub.dev/packages/cryptography> |
| csslib | 1.0.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/csslib> |
| dart_style | 3.1.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/dart_style> |
| dartx | 1.2.0 | Apache-2.0 | transitive | <https://pub.dev/packages/dartx> |
| dbus | 0.7.11 | MPL-2.0 | transitive | <https://pub.dev/packages/dbus> |
| device_info_plus | 11.5.0 | BSD-3-Clause | direct main | <https://pub.dev/packages/device_info_plus> |
| device_info_plus_platform_interface | 7.0.3 | BSD-3-Clause | transitive | <https://pub.dev/packages/device_info_plus_platform_interface> |
| disk_space_2 | 1.0.12 | MIT | direct main | <https://pub.dev/packages/disk_space_2> |
| fake_async | 1.3.3 | Apache-2.0 | direct dev | <https://pub.dev/packages/fake_async> |
| ffi | 2.1.5 | BSD-3-Clause | transitive | <https://pub.dev/packages/ffi> |
| file | 7.0.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/file> |
| file_picker | 8.3.2 | MIT | direct main | <https://pub.dev/packages/file_picker> |
| fixnum | 1.1.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/fixnum> |
| flutter | 0.0.0 | BSD-3-Clause | direct main | <https://flutter.dev/> |
| flutter_archive | 6.0.4 | BSD-3-Clause | direct main | <https://pub.dev/packages/flutter_archive> |
| flutter_driver | 0.0.0 | BSD-3-Clause | transitive | <https://flutter.dev/> |
| flutter_flavorizr | 2.4.1 | MIT | direct dev | <https://pub.dev/packages/flutter_flavorizr> |
| flutter_gen_core | 5.10.0 | MIT | transitive | <https://pub.dev/packages/flutter_gen_core> |
| flutter_gen_runner | 5.10.0 | MIT | direct dev | <https://pub.dev/packages/flutter_gen_runner> |
| flutter_lints | 4.0.0 | BSD-3-Clause | direct dev | <https://pub.dev/packages/flutter_lints> |
| flutter_native_splash | 2.4.7 | MIT | direct main | <https://pub.dev/packages/flutter_native_splash> |
| flutter_onnxruntime | 1.7.1 | MIT | direct main | <https://pub.dev/packages/flutter_onnxruntime> |
| flutter_plugin_android_lifecycle | 2.0.33 | BSD-3-Clause | transitive | <https://pub.dev/packages/flutter_plugin_android_lifecycle> |
| flutter_secure_storage | 9.2.4 | BSD-3-Clause | direct main | <https://pub.dev/packages/flutter_secure_storage> |
| flutter_secure_storage_linux | 1.2.3 | BSD-3-Clause | transitive | <https://pub.dev/packages/flutter_secure_storage_linux> |
| flutter_secure_storage_macos | 3.1.3 | BSD-3-Clause | transitive | <https://pub.dev/packages/flutter_secure_storage_macos> |
| flutter_secure_storage_platform_interface | 1.1.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/flutter_secure_storage_platform_interface> |
| flutter_secure_storage_web | 1.2.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/flutter_secure_storage_web> |
| flutter_secure_storage_windows | 3.1.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/flutter_secure_storage_windows> |
| flutter_test | 0.0.0 | BSD-3-Clause | direct dev | <https://flutter.dev/> |
| flutter_web_plugins | 0.0.0 | BSD-3-Clause | transitive | <https://flutter.dev/> |
| font_awesome_flutter | 10.12.0 | MIT | direct main | <https://pub.dev/packages/font_awesome_flutter> |
| frontend_server_client | 4.0.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/frontend_server_client> |
| fuchsia_remote_debug_protocol | 0.0.0 | BSD-3-Clause | transitive | <https://flutter.dev/> |
| glob | 2.1.3 | BSD-3-Clause | transitive | <https://pub.dev/packages/glob> |
| graphs | 2.3.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/graphs> |
| group_button | 5.3.4 | MIT | transitive | <https://pub.dev/packages/group_button> |
| hashcodes | 2.0.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/hashcodes> |
| html | 0.15.6 | MIT | transitive | <https://pub.dev/packages/html> |
| http | 1.6.0 | BSD-3-Clause | direct main | <https://pub.dev/packages/http> |
| http_multi_server | 3.2.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/http_multi_server> |
| http_parser | 4.1.2 | BSD-3-Clause | direct main | <https://pub.dev/packages/http_parser> |
| image | 4.5.4 | MIT | transitive | <https://pub.dev/packages/image> |
| image_size_getter | 2.4.1 | Apache-2.0 | transitive | <https://pub.dev/packages/image_size_getter> |
| inject_js | 2.1.0 | Apache-2.0 | transitive | <https://pub.dev/packages/inject_js> |
| integration_test | 0.0.0 | BSD-3-Clause | direct dev | <https://flutter.dev/> |
| intl | 0.20.2 | BSD-3-Clause | direct main | <https://pub.dev/packages/intl> |
| io | 1.0.5 | BSD-3-Clause | transitive | <https://pub.dev/packages/io> |
| js | 0.7.2 | BSD-3-Clause | direct overridden | <https://pub.dev/packages/js> |
| json_annotation | 4.9.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/json_annotation> |
| just_audio | 0.9.46 | Apache-2.0 AND MIT | direct main | <https://pub.dev/packages/just_audio> |
| just_audio_platform_interface | 4.6.0 | MIT | transitive | <https://pub.dev/packages/just_audio_platform_interface> |
| just_audio_web | 0.4.16 | MIT | transitive | <https://pub.dev/packages/just_audio_web> |
| leak_tracker | 11.0.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/leak_tracker> |
| leak_tracker_flutter_testing | 3.0.10 | BSD-3-Clause | transitive | <https://pub.dev/packages/leak_tracker_flutter_testing> |
| leak_tracker_testing | 3.0.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/leak_tracker_testing> |
| lints | 4.0.0 | BSD-3-Clause | direct dev | <https://pub.dev/packages/lints> |
| logging | 1.3.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/logging> |
| mason_logger | 0.3.3 | MIT | transitive | <https://pub.dev/packages/mason_logger> |
| matcher | 0.12.17 | BSD-3-Clause | transitive | <https://pub.dev/packages/matcher> |
| material_color_utilities | 0.11.1 | Apache-2.0 | transitive | <https://pub.dev/packages/material_color_utilities> |
| mcumgr_flutter | 0.4.2 | BSD-3-Clause | direct main | <https://pub.dev/packages/mcumgr_flutter> |
| meta | 1.16.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/meta> |
| mime | 2.0.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/mime> |
| nested | 1.0.0 | MIT | transitive | <https://pub.dev/packages/nested> |
| nm | 0.5.0 | MPL-2.0 | transitive | <https://pub.dev/packages/nm> |
| nordic_dfu | 6.2.0 | MIT | direct main | <https://pub.dev/packages/nordic_dfu> |
| opus_dart | 3.0.1 | BSD-2-Clause | direct main | <https://github.com/mdmohsin7/opus_dart> |
| opus_flutter | 3.0.3 | BSD-2-Clause | direct main | <https://pub.dev/packages/opus_flutter> |
| opus_flutter_android | 3.0.1 | BSD-2-Clause AND BSD-3-Clause (bundles libopus source) | direct overridden | <https://github.com/mdmohsin7/opus_flutter> |
| opus_flutter_ios | 3.0.0 | BSD-2-Clause AND BSD-3-Clause | direct overridden | <https://pub.dev/packages/opus_flutter_ios> |
| opus_flutter_platform_interface | 3.0.0 | BSD-2-Clause | transitive | <https://pub.dev/packages/opus_flutter_platform_interface> |
| opus_flutter_web | 3.0.3 | BSD-2-Clause AND BSD-3-Clause (ships libopus.wasm) | transitive | <https://pub.dev/packages/opus_flutter_web> |
| opus_flutter_windows | 3.0.0 | BSD-2-Clause AND BSD-3-Clause (ships libopus DLL blobs) | transitive | <https://pub.dev/packages/opus_flutter_windows> |
| package_config | 2.2.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/package_config> |
| package_info_plus | 8.3.1 | BSD-3-Clause | direct main | <https://pub.dev/packages/package_info_plus> |
| package_info_plus_platform_interface | 3.2.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/package_info_plus_platform_interface> |
| path | 1.9.1 | BSD-3-Clause | direct main | <https://pub.dev/packages/path> |
| path_parsing | 1.1.0 | MIT | transitive | <https://pub.dev/packages/path_parsing> |
| path_provider | 2.1.5 | BSD-3-Clause | direct main | <https://pub.dev/packages/path_provider> |
| path_provider_android | 2.2.22 | BSD-3-Clause | transitive | <https://pub.dev/packages/path_provider_android> |
| path_provider_foundation | 2.5.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/path_provider_foundation> |
| path_provider_linux | 2.2.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/path_provider_linux> |
| path_provider_platform_interface | 2.1.2 | BSD-3-Clause | direct dev | <https://pub.dev/packages/path_provider_platform_interface> |
| path_provider_windows | 2.3.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/path_provider_windows> |
| permission_handler | 12.0.1 | MIT | direct main | <https://pub.dev/packages/permission_handler> |
| permission_handler_android | 13.0.1 | MIT | transitive | <https://pub.dev/packages/permission_handler_android> |
| permission_handler_apple | 9.4.7 | MIT | transitive | <https://pub.dev/packages/permission_handler_apple> |
| permission_handler_html | 0.1.3+5 | MIT | transitive | <https://pub.dev/packages/permission_handler_html> |
| permission_handler_platform_interface | 4.3.0 | MIT | transitive | <https://pub.dev/packages/permission_handler_platform_interface> |
| permission_handler_windows | 0.2.1 | MIT | transitive | <https://pub.dev/packages/permission_handler_windows> |
| petitparser | 7.0.1 | MIT | transitive | <https://pub.dev/packages/petitparser> |
| pigeon | 26.1.0 | BSD-3-Clause | direct main | <https://pub.dev/packages/pigeon> |
| platform | 3.1.6 | BSD-3-Clause | transitive | <https://pub.dev/packages/platform> |
| plugin_platform_interface | 2.1.8 | BSD-3-Clause | direct dev | <https://pub.dev/packages/plugin_platform_interface> |
| pointycastle | 4.0.0 | MIT | direct main | <https://pub.dev/packages/pointycastle> |
| pool | 1.5.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/pool> |
| posix | 6.0.3 | MIT | transitive | <https://pub.dev/packages/posix> |
| process | 5.0.6 | BSD-3-Clause | transitive | <https://pub.dev/packages/process> |
| protobuf | 3.1.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/protobuf> |
| provider | 6.1.5+1 | MIT | direct main | <https://pub.dev/packages/provider> |
| pub_semver | 2.2.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/pub_semver> |
| pubspec_parse | 1.5.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/pubspec_parse> |
| record | 6.2.1 | BSD-3-Clause | direct main | <https://pub.dev/packages/record> |
| record_android | 1.5.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/record_android> |
| record_ios | 1.2.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/record_ios> |
| record_linux | 1.3.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/record_linux> |
| record_macos | 1.2.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/record_macos> |
| record_platform_interface | 1.6.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/record_platform_interface> |
| record_web | 1.3.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/record_web> |
| record_windows | 1.0.7 | BSD-3-Clause | transitive | <https://pub.dev/packages/record_windows> |
| rxdart | 0.27.7 | Apache-2.0 | transitive | <https://pub.dev/packages/rxdart> |
| share_plus | 11.0.0 | BSD-3-Clause | direct main | <https://pub.dev/packages/share_plus> |
| share_plus_platform_interface | 6.1.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/share_plus_platform_interface> |
| shared_preferences | 2.5.3 | BSD-3-Clause | direct main | <https://pub.dev/packages/shared_preferences> |
| shared_preferences_android | 2.4.18 | BSD-3-Clause | transitive | <https://pub.dev/packages/shared_preferences_android> |
| shared_preferences_foundation | 2.5.6 | BSD-3-Clause | transitive | <https://pub.dev/packages/shared_preferences_foundation> |
| shared_preferences_linux | 2.4.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/shared_preferences_linux> |
| shared_preferences_platform_interface | 2.4.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/shared_preferences_platform_interface> |
| shared_preferences_web | 2.4.3 | BSD-3-Clause | transitive | <https://pub.dev/packages/shared_preferences_web> |
| shared_preferences_windows | 2.4.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/shared_preferences_windows> |
| shelf | 1.4.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/shelf> |
| shelf_web_socket | 3.0.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/shelf_web_socket> |
| sky_engine | 0.0.0 | BSD-3-Clause AND many (Flutter engine third party set, collected in NOTICES) | transitive | <https://flutter.dev/> |
| source_span | 1.10.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/source_span> |
| sprintf | 7.0.0 | BSD-2-Clause | transitive | <https://pub.dev/packages/sprintf> |
| stack_trace | 1.12.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/stack_trace> |
| stream_channel | 2.1.4 | BSD-3-Clause | transitive | <https://pub.dev/packages/stream_channel> |
| stream_transform | 2.1.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/stream_transform> |
| string_scanner | 1.4.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/string_scanner> |
| sync_http | 0.3.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/sync_http> |
| synchronized | 3.4.0 | MIT | transitive | <https://pub.dev/packages/synchronized> |
| talker | 5.1.9 | MIT | transitive | <https://pub.dev/packages/talker> |
| talker_flutter | 5.0.0 | MIT | direct main | <https://pub.dev/packages/talker_flutter> |
| talker_logger | 5.1.9 | MIT | transitive | <https://pub.dev/packages/talker_logger> |
| term_glyph | 1.2.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/term_glyph> |
| test_api | 0.7.6 | BSD-3-Clause | transitive | <https://pub.dev/packages/test_api> |
| time | 2.1.6 | MIT | transitive | <https://pub.dev/packages/time> |
| timing | 1.0.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/timing> |
| tuple | 2.0.2 | BSD-2-Clause | transitive | <https://pub.dev/packages/tuple> |
| typed_data | 1.4.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/typed_data> |
| universal_io | 2.3.1 | Apache-2.0 | transitive | <https://pub.dev/packages/universal_io> |
| url_launcher_linux | 3.2.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/url_launcher_linux> |
| url_launcher_platform_interface | 2.3.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/url_launcher_platform_interface> |
| url_launcher_web | 2.4.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/url_launcher_web> |
| url_launcher_windows | 3.1.5 | BSD-3-Clause | transitive | <https://pub.dev/packages/url_launcher_windows> |
| uuid | 4.5.2 | MIT | direct main | <https://pub.dev/packages/uuid> |
| vector_graphics_codec | 1.1.13 | BSD-3-Clause | transitive | <https://pub.dev/packages/vector_graphics_codec> |
| vector_graphics_compiler | 1.1.19 | BSD-3-Clause | transitive | <https://pub.dev/packages/vector_graphics_compiler> |
| vector_math | 2.2.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/vector_math> |
| vm_service | 15.0.2 | BSD-3-Clause | transitive | <https://pub.dev/packages/vm_service> |
| wakelock_plus | 1.3.3 | BSD-3-Clause | direct main | <https://pub.dev/packages/wakelock_plus> |
| wakelock_plus_platform_interface | 1.3.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/wakelock_plus_platform_interface> |
| wasm_ffi | 2.0.7 | BSD-2-Clause | transitive | <https://pub.dev/packages/wasm_ffi> |
| watcher | 1.2.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/watcher> |
| web | 1.1.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/web> |
| web_ffi | 0.7.2 | BSD-2-Clause | transitive | <https://pub.dev/packages/web_ffi> |
| web_socket | 1.0.1 | BSD-3-Clause | transitive | <https://pub.dev/packages/web_socket> |
| web_socket_channel | 3.0.3 | BSD-3-Clause | transitive | <https://pub.dev/packages/web_socket_channel> |
| webdriver | 3.2.0 | Apache-2.0 | transitive | <https://pub.dev/packages/webdriver> |
| webview_flutter | 4.13.0 | BSD-3-Clause | direct main | <https://pub.dev/packages/webview_flutter> |
| webview_flutter_android | 4.10.11 | BSD-3-Clause | transitive | <https://pub.dev/packages/webview_flutter_android> |
| webview_flutter_platform_interface | 2.14.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/webview_flutter_platform_interface> |
| webview_flutter_wkwebview | 3.23.5 | BSD-3-Clause | transitive | <https://pub.dev/packages/webview_flutter_wkwebview> |
| win32 | 5.15.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/win32> |
| win32_registry | 2.1.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/win32_registry> |
| xdg_directories | 1.1.0 | BSD-3-Clause | transitive | <https://pub.dev/packages/xdg_directories> |
| xml | 6.6.1 | MIT | transitive | <https://pub.dev/packages/xml> |
| yaml | 3.1.3 | MIT | transitive | <https://pub.dev/packages/yaml> |

### Android libraries (Gradle and Maven)

| Artifact | Version | Licence | Brought in by | Link |
|---|---|---|---|---|
| androidx.* (activity, annotation, appcompat, core, datastore, fragment, lifecycle, media, preference, room, savedstate, security-crypto, sqlite, startup, webkit, window, work and the others in the APK) | 1.0.0 to 2.9.1 | Apache-2.0 | app build.gradle, plugins | <https://developer.android.com/jetpack/androidx> |
| androidx.constraintlayout:constraintlayout | 2.0.0-alpha3 | Apache-2.0 | app | <https://mvnrepository.com/artifact/androidx.constraintlayout/constraintlayout> |
| androidx.multidex:multidex | 2.0.1 | Apache-2.0 | app | <https://mvnrepository.com/artifact/androidx.multidex/multidex> |
| androidx.work:work-runtime-ktx | 2.9.1 | Apache-2.0 | app | <https://mvnrepository.com/artifact/androidx.work/work-runtime-ktx> |
| androidx.media3:media3-exoplayer (plus dash, hls, smoothstreaming) | 1.4.1 | Apache-2.0 | just_audio | <https://mvnrepository.com/artifact/androidx.media3/media3-exoplayer> |
| org.jetbrains.kotlin:kotlin-stdlib, kotlinx-coroutines-core, kotlinx-coroutines-android | 2.1.0, 1.9.0 | Apache-2.0 | Kotlin, plugins | <https://mvnrepository.com/artifact/org.jetbrains.kotlin/kotlin-stdlib> |
| org.jetbrains:annotations | 24.0.0 | Apache-2.0 | mcumgr-core | <https://mvnrepository.com/artifact/org.jetbrains/annotations> |
| com.squareup.okhttp3:okhttp, com.squareup.okio:okio | 4.12.0, 3.x | Apache-2.0 | app | <https://mvnrepository.com/artifact/com.squareup.okhttp3/okhttp> |
| com.microsoft.onnxruntime:onnxruntime-android | 1.22.0 | MIT | app, flutter_onnxruntime | <https://mvnrepository.com/artifact/com.microsoft.onnxruntime/onnxruntime-android> |
| com.google.crypto.tink:tink-android | 1.9.0 | Apache-2.0 | flutter_secure_storage | <https://mvnrepository.com/artifact/com.google.crypto.tink/tink-android> |
| com.google.protobuf:protobuf-kotlin-lite, protobuf-javalite | 3.25.1 | BSD-3-Clause | mcumgr_flutter | <https://mvnrepository.com/artifact/com.google.protobuf/protobuf-kotlin-lite> |
| no.nordicsemi.android:mcumgr-ble, mcumgr-core | 1.8.2 | Apache-2.0 | mcumgr_flutter | <https://mvnrepository.com/artifact/no.nordicsemi.android/mcumgr-ble> |
| no.nordicsemi.android:ble | 2.7.2 | BSD-3-Clause | mcumgr-ble | <https://mvnrepository.com/artifact/no.nordicsemi.android/ble> |
| no.nordicsemi.android:dfu | 2.5.0 | BSD-3-Clause | nordic_dfu | <https://mvnrepository.com/artifact/no.nordicsemi.android/dfu> |
| com.fasterxml.jackson.core:jackson-core, jackson-databind, com.fasterxml.jackson.dataformat:jackson-dataformat-cbor | 2.14.2 | Apache-2.0 | mcumgr-core | <https://mvnrepository.com/artifact/com.fasterxml.jackson.core/jackson-core> |
| org.slf4j:slf4j-api | 1.7.36 | MIT | mcumgr-core | <https://mvnrepository.com/artifact/org.slf4j/slf4j-api> |
| junit:junit, org.hamcrest:hamcrest-core | 4.12, 1.3 | EPL-1.0, BSD-3-Clause | androidx.test:runner from integration_test (dev) | <https://mvnrepository.com/artifact/junit/junit> |

### Native libraries in the APK

| Library | From | Licence | Link |
|---|---|---|---|
| libflutter.so | Flutter engine | BSD-3-Clause, plus the engine's third party set (Skia BSD-3-Clause, ICU Unicode-3.0, BoringSSL OpenSSL AND ISC, HarfBuzz MIT, FreeType FTL, zlib, libpng, libjpeg-turbo, libwebp and others) | <https://github.com/flutter/engine> |
| libonnxruntime.so, libonnxruntime4j_jni.so | com.microsoft.onnxruntime:onnxruntime-android:1.22.0 | MIT, plus ONNX Runtime's ThirdPartyNotices.txt (protobuf BSD-3-Clause, abseil Apache-2.0, Eigen MPL-2.0, re2 BSD-3-Clause, flatbuffers Apache-2.0 and others) | <https://github.com/microsoft/onnxruntime> |
| libopus.so | opus_flutter_android (git, mdmohsin7/opus_flutter), built from the libopus source it carries | BSD-3-Clause (Xiph), plus royalty free Opus patent grants | <https://opus-codec.org/> |
| libopusenc.so | small shim built next to libopus by the same plugin | BSD-3-Clause | <https://opus-codec.org/> |
| libdatastore_shared_counter.so | androidx.datastore 1.1.7 | Apache-2.0 | <https://developer.android.com/jetpack/androidx/releases/datastore> |

### Assets in the APK

| Asset | Licence | Note |
|---|---|---|
| assets/models/silero_vad.onnx (Silero VAD v6.2.1) | MIT (Silero Team) | keep the MIT notice (THIRD_PARTY_NOTICES.md has it) |
| fonts/MaterialIcons-Regular.otf | Apache-2.0 (Google) | none |
| packages/font_awesome_flutter/lib/fonts/Font-Awesome-7-*.otf | OFL-1.1 (fonts), CC-BY-4.0 (icons) | attribution is inside the font files; brand icons are trademarks of their owners |
| packages/opus_flutter_web/assets/libopus.wasm, libopus.js | BSD-3-Clause | dead weight on Android; licence clear |
| packages/opus_flutter_windows/assets/libopus_x64.dll.blob, libopus_x86.dll.blob, opus_license.txt | BSD-3-Clause | dead weight on Android; licence clear |
| packages/record_web/assets/js/*.js, packages/wakelock_plus/assets/no_sleep.js | BSD-3-Clause, MIT | none |
| packages/mcumgr_flutter/assets/mock_logs.txt | BSD-3-Clause | none |
| assets/images/app_launcher_icon.png, splash*.png | owner | none |
| assets/images/omi-without-rope*.webp | MIT (Based Hardware) | trademark: Omi's product look; fine to identify the supported device |
| NOTICES.Z (generated by Flutter) | not applicable | this is how the Dart package notices ship. Note that it does not cover the Gradle and native libraries above |

### The `omi/` folder (keeps its own licence)

| Path | What | Licence | Note |
|---|---|---|---|
| omi/firmware/omi/src/aad.c, omi/firmware/omi/omi.conf | Two files of the Omi firmware that a test of the app reads | MIT (Omi, Based Hardware) | keep the headers |

## 4. People

* Sajid Ahamed, the owner and the author of Texzel.
* The contributors who signed the CLA (see `CONTRIBUTING.md`).
* Everyone named in `NOTICE`.
