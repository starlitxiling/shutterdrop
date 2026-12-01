COMPOSE := docker compose -f docker-compose.yml

.PHONY: docker-build shell test-core test-drivers test-native test-app test-android test-swift analyze build-apk build-apk-release build-apk-prod build-web sim-server audit-apk smoke-mumu verify-fast verify-release verify-all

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
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter build apk --release --target-platform android-arm64 --split-debug-info=build/app/outputs/symbols --obfuscate --dart-define=ENABLE_DEMO_SIM=false"

build-web:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter build web --release --no-web-resources-cdn"

sim-server:
	$(COMPOSE) up camera-sim

audit-apk:
	./scripts/audit_apk.sh

smoke-mumu:
	./scripts/smoke_mumu.sh

verify-fast: test-core test-drivers test-native test-app

verify-release: verify-fast test-android build-apk-release audit-apk

verify-all: test-core test-drivers test-native test-app test-android test-swift build-apk build-apk-release build-web
