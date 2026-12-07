COMPOSE := docker compose -f docker-compose.yml

.PHONY: docker-build shell test-core test-drivers test-native test-app test-android test-swift analyze build-apk build-apk-release build-apk-prod build-web sim-server audit-apk smoke-mumu dev-run dev-reload dev-restart dev-install-debug dev-stop verify-fast verify-release verify-all

docker-build:
	$(COMPOSE) build dev

shell:
	$(COMPOSE) run --rm dev bash

test-core:
	$(COMPOSE) run --rm dev bash -c "cd packages/camera_core && dart pub get && dart analyze --fatal-infos && dart test"

test-drivers:
	$(COMPOSE) run --rm dev bash -c "cd packages/camera_drivers && dart pub get && dart analyze --fatal-infos && dart test"

test-native:
	$(COMPOSE) run --rm dev bash -c "cd packages/shutterdrop_native && flutter pub get && flutter analyze && flutter test"

test-app:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter analyze && flutter test"

test-android:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter build apk --config-only --target-platform android-arm64 && cd android && ./gradlew :shutterdrop_native:testDebugUnitTest"

test-swift:
	cd packages/shutterdrop_native/ios/SwiftCore && swift test && cd ../Classes && swiftc -parse *.swift

analyze:
	$(COMPOSE) run --rm dev bash -c "cd packages/camera_core && dart pub get && dart analyze --fatal-infos && cd /workspace/packages/camera_drivers && dart pub get && dart analyze --fatal-infos && cd /workspace/packages/shutterdrop_native && flutter pub get && flutter analyze && cd /workspace/app && flutter pub get && flutter analyze"

build-apk:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter build apk --debug --target-platform android-arm64"

build-apk-release:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter build apk --release --target-platform android-arm64 --split-debug-info=build/app/outputs/symbols --obfuscate"

build-apk-prod:
	$(COMPOSE) run --rm dev bash -c 'set -euo pipefail; cd app; APK_DIR=build/app/outputs/flutter-apk; BACKUP=""; if [[ -f "$$APK_DIR/app-release.apk" ]]; then BACKUP="$$APK_DIR/.app-release.apk.bak"; cp -p "$$APK_DIR/app-release.apk" "$$BACKUP"; fi; restore() { if [[ -n "$$BACKUP" && -f "$$BACKUP" ]]; then mv "$$BACKUP" "$$APK_DIR/app-release.apk"; fi; }; trap restore EXIT; flutter pub get && flutter build apk --release --target-platform android-arm64 --split-debug-info=build/app/outputs/symbols-prod --obfuscate --dart-define=ENABLE_DEMO_SIM=false && mv "$$APK_DIR/app-release.apk" "$$APK_DIR/app-prod-release.apk"'

build-web:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter build web --release --no-web-resources-cdn"

sim-server:
	$(COMPOSE) up camera-sim

audit-apk:
	./scripts/audit_apk.sh

smoke-mumu:
	./scripts/smoke_mumu.sh

dev-run:
	./scripts/dev_hot_reload.sh run

dev-reload:
	./scripts/dev_hot_reload.sh reload

dev-restart:
	./scripts/dev_hot_reload.sh restart

dev-install-debug:
	./scripts/dev_hot_reload.sh install

dev-stop:
	./scripts/dev_hot_reload.sh stop

verify-fast: test-core test-drivers test-native test-app

verify-release: verify-fast test-android build-apk-release audit-apk

verify-all: test-core test-drivers test-native test-app test-android test-swift build-apk build-apk-release build-web
