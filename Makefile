COMPOSE := docker compose -f docker-compose.yml

.PHONY: docker-build shell test-ptp test-app test-android test-swift analyze build-apk build-apk-release build-web sim-server verify-all

docker-build:
	$(COMPOSE) build dev

shell:
	$(COMPOSE) run --rm dev bash

test-ptp:
	$(COMPOSE) run --rm dev bash -c "cd packages/nikon_ptp && dart pub get && dart analyze --fatal-infos && dart test"

test-app:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter analyze && flutter test"

test-android:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter build apk --config-only --target-platform android-arm64 && cd android && ./gradlew :zbridge_native:testDebugUnitTest"

test-swift:
	cd packages/zbridge_native/ios/SwiftCore && swift test && cd ../Classes && swiftc -parse *.swift

analyze:
	$(COMPOSE) run --rm dev bash -c "cd packages/nikon_ptp && dart pub get && dart analyze --fatal-infos && cd /workspace/packages/zbridge_native && flutter pub get && flutter analyze && cd /workspace/app && flutter pub get && flutter analyze"

build-apk:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter build apk --debug --target-platform android-arm64"

build-apk-release:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter build apk --release --target-platform android-arm64"

build-web:
	$(COMPOSE) run --rm dev bash -c "cd app && flutter pub get && flutter build web --release"

sim-server:
	$(COMPOSE) up z5-sim

verify-all: test-ptp test-app test-android test-swift build-apk build-apk-release build-web
