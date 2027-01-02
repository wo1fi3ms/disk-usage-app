DERIVED_DATA := build/DerivedData
PRODUCT_NAME := $(shell sed -n 's/^PRODUCT_NAME = //p' Config/App.xcconfig)
APP := $(DERIVED_DATA)/Build/Products/Release/$(PRODUCT_NAME).app
SWIFT_SOURCES := App Helper Packages/Core/Package.swift Packages/Core/Sources Packages/Core/Tests scripts/render
CATALOGS := $(wildcard App/*.xcstrings)
export PYTHONDONTWRITEBYTECODE := 1

.PHONY: build test test-package test-scripts check format format-check strings-check personal-data-check \
	privileges-check bundle-check store-check

# Evrensel uygulamayı imza kimliği olmadan derler / Builds the universal app without a signing identity
build:
	xcodebuild -project App.xcodeproj -scheme App -configuration Release \
		-derivedDataPath $(DERIVED_DATA) -destination 'generic/platform=macOS' -quiet build
	@echo "Built $(APP)"

# İkisi birbirinden bağımsız: `make -j2 test` / The two are independent: `make -j2 test`
test: test-package test-scripts

test-package:
	swift test --package-path Packages/Core

test-scripts:
	python3 scripts/run_tests.py

check: format-check strings-check personal-data-check privileges-check bundle-check

format:
	xcrun swift-format format --in-place --recursive $(SWIFT_SOURCES)

format-check:
	xcrun swift-format lint --strict --recursive $(SWIFT_SOURCES)

# Koddaki metinleri derleyiciden alır, bu yüzden önce derler / Takes the strings from the compiler, so it builds first
strings-check: build
	python3 scripts/check_translations.py $(CATALOGS) \
		--stringsdata $(DERIVED_DATA)/Build/Intermediates.noindex/App.build

personal-data-check:
	python3 scripts/check_personal_data.py

# Yönetici yetkisine dokunan çağrılar yalnızca kendi dosyalarında durur
# Calls that touch administrator rights stay in the files made for them
privileges-check:
	python3 scripts/check_privileges.py

# Pakette tam olarak beklenen dosyalar var / The bundle holds exactly the files it should
bundle-check: build
	python3 scripts/check_bundle.py $(APP)

# Mağaza derlemesinde yönetici taramasından hiçbir şey yoktur; ayrıca derlediği için `check` içinde değildir
# A store build holds nothing of the administrator scan; not part of `check`, because it builds once more
store-check:
	xcodebuild -project App.xcodeproj -scheme App -configuration Release \
		-derivedDataPath build/StoreData -destination 'generic/platform=macOS' \
		ARCHS=arm64 ADMIN_SCAN=NO -quiet build
	python3 scripts/check_bundle.py --store build/StoreData/Build/Products/Release/$(PRODUCT_NAME).app
