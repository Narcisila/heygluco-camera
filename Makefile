.PHONY: help generate build build-sim test typecheck strict clean icon card install

PROJECT      := DualCamStudio.xcodeproj
SCHEME       := DualCamStudio
SIM_NAME     ?= iPhone 17 Pro Max
DERIVED      := build

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

generate: ## Regenerate the Xcode project from project.yml
	@xcodegen generate

build: generate ## Build for a physical iPhone (no signing)
	@xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-destination 'generic/platform=iOS' -configuration Debug \
		CODE_SIGNING_ALLOWED=NO build

build-sim: generate ## Build for the Simulator
	@xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-destination 'platform=iOS Simulator,name=$(SIM_NAME)' \
		-configuration Debug build

test: generate ## Run the unit and UI test suites in the Simulator
	@xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-destination 'platform=iOS Simulator,name=$(SIM_NAME)' \
		test

typecheck: ## Fast type-check of all sources, no linking (seconds, not minutes)
	@bash scripts/typecheck.sh

strict: generate ## Build with warnings promoted to errors — the zero-warning gate
	@xcodebuild -project $(PROJECT) -scheme $(SCHEME) \
		-destination 'generic/platform=iOS' -configuration Release \
		CODE_SIGNING_ALLOWED=NO \
		SWIFT_TREAT_WARNINGS_AS_ERRORS=YES \
		GCC_TREAT_WARNINGS_AS_ERRORS=YES build

install: generate ## Build, install and launch on a connected iPhone, then stream logs
	@bash scripts/install-device.sh

card: ## Re-render the GitHub social preview card
	@swift scripts/MakeSocialCard.swift docs/images/social-card.png

icon: ## Re-render the app icon from source
	@swift scripts/MakeIcon.swift \
		Sources/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png

clean: ## Remove build products
	@rm -rf $(DERIVED) DerivedData
	@xcodebuild -project $(PROJECT) -scheme $(SCHEME) clean >/dev/null 2>&1 || true
