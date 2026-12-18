# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require_relative 'candidate'

module QualificationPolicy
  # Unmarked reports predate the rehearsal and are live evidence.
  def self.evidence_mode
    'live'
  end

  LOCAL_CHECKS = {
    'candidate-integrity' => ['inspection', 'candidate-archive', 'Release', 'Verify the signature, ZIP contents and staged DocC against the original manifest.'],
    'history-package-debug' => ['runtime', 'source-package', 'Debug', 'Exercise History Transaction and Undo Group atomicity, reconstruction, retention, refusal and recovery in the Debug package.'],
    'history-package-release' => ['runtime', 'source-package', 'Release', 'Exercise production History, retained state and receipt behavior in the Release package.'],
    'native-mac-debug' => ['runtime', 'native-project', 'Debug', 'Run both native XCTest bundles on the current Mac.'],
    'native-ios-debug' => ['runtime', 'native-project', 'Debug', 'Run both native XCTest bundles on the matched iOS simulator.'],
    'mac-interruption' => ['runtime', 'source-package', 'Debug', 'Exercise process interruption during preparation and after host acceptance.'],
    'docc-examples-debug' => ['build', 'documentation', 'Debug', 'Compile the DocC examples in Debug.'],
    'docc-examples-release' => ['build', 'documentation', 'Release', 'Compile the DocC examples in Release.']
  }.freeze

  MANUAL_CHECKS = {
    'history-upgrade' => ['runtime', 'binary-xcframework', 'Verify supported released histories on copies, including unsupported-store refusal and original History and host-state preservation.'],
    'architecture-builds' => ['build', 'candidate-archive', 'Inspect macOS arm64/x86_64, iOS device arm64 and iOS simulator arm64/x86_64 builds, interfaces, resources, deployment declarations and per-architecture binary/dSYM UUIDs.'],
    'macos-floor' => ['runtime', 'native-project', 'Run the native behavioral cases on the macOS 14 floor.'],
    'macos-current' => ['runtime', 'native-project', 'Run the native behavioral cases on the selected current macOS.'],
    'iphone-floor' => ['runtime', 'native-project', 'Run the iPhone native behavioral cases on the iOS 17 floor.'],
    'iphone-current' => ['runtime', 'native-project', 'Run the iPhone native behavioral cases on the selected current iOS.'],
    'ipad-floor' => ['runtime', 'native-project', 'Run the iPad native behavioral cases on the iPadOS 17 floor.'],
    'ipad-current' => ['runtime', 'native-project', 'Run the iPad native behavioral cases on the selected current iPadOS.'],
    'mobile-interruption' => ['runtime', 'native-project', 'Exercise mobile process interruption and suspension, then verify History, receipts and recovery.'],
    'physical-behavior' => ['review', 'native-project', 'Record the physical questions that apply and observations or a maintainer decision revising the scope.'],
    'scale-mac' => ['scale', 'source-package', 'Complete the Mac 10,000-group workload, three deterministic runs and ten fresh reopens per run within the declared guards.'],
    'scale-ios' => ['scale', 'native-project', 'Complete the iOS 10,000-group workload, three deterministic runs and ten fresh reopens per run within the declared guards.'],
    'scale-resource-refusal' => ['runtime', 'source-package', 'Exercise a declared resource guard and verify that refusal preserves durable state.'],
    'installed-package' => ['runtime', 'source-package', 'Build and launch an independent package consumer, including resource access and close/reopen.'],
    'installed-native' => ['runtime', 'native-project', 'Build and launch independent native consumers, including resource access, close/reopen and one runtime per process.'],
    'installed-binary' => ['runtime', 'binary-xcframework', 'Install and launch independent consumers of the exact binary ZIP, including shared macOS installation and one runtime per process.'],
    'distribution-archive' => ['runtime', 'binary-xcframework', 'Archive, export and launch the installed consumer using the exact distribution artifact.'],
    'symbolication' => ['inspection', 'candidate-archive', 'Verify useful symbolication with the candidate binary, dSYM and matching UUIDs.'],
    'docc-links-license' => ['inspection', 'documentation', 'Verify links, license and provenance in staged release DocC.'],
    'hosted-documentation' => ['inspection', 'documentation', 'Inspect the exact staged documentation on a private preview host at the numbered release route.'],
    'scale-performance' => ['advisory', 'source-package', 'Record latency, memory, storage and any larger scale measurements in the measured environment.']
  }.freeze

  RECOVERY_CHECKS = {
    'recovery-refusal' => ['runtime', 'binary-xcframework', 'Verify the affected recovery paths refuse ordinary edits without changing History, host state or receipts.'],
    'recovery-fresh-reopen' => ['runtime', 'binary-xcframework', 'Reopen the refused history in a fresh process and verify eligibility, retained originals, and the authoritative receipt outcome.']
  }.freeze

  OS_GATES = {
    'macos-floor' => ['macOS', 14], 'macos-current' => ['macOS', nil],
    'iphone-floor' => ['iOS', 17], 'iphone-current' => ['iOS', nil],
    'ipad-floor' => ['iPadOS', 17], 'ipad-current' => ['iPadOS', nil]
  }.freeze

  INTEL_WAIVER = {
    'check' => 'intel-runtime', 'description' => 'Dedicated Intel Mac and Intel simulator execution.',
    'required' => false, 'kind' => 'runtime', 'classification' => 'policy', 'status' => 'waived',
    'limitation' => 'Dedicated Intel Mac and Intel simulator execution is outside the accepted runtime matrix.',
    'authority' => 'https://github.com/Folio-Suite/UndoKit/issues/57'
  }.freeze

  module_function

  def required_profile(audit, branch, requested)
    recovery = audit.fetch('fixes').any? do |fix|
      source = fix.fetch('source')
      source['issue'] == 127 && source['publishedIn'].nil? && source['branch'] == branch
    end
    recovery ? 'recovery-patch' : requested
  end

  def sanitized_audit(audit)
    destinations = audit.fetch('fixes').flat_map do |fix|
      source_issue = fix.fetch('source').fetch('issue')
      fix.fetch('destinations').map do |destination|
        entry = destination.slice('requiredBy', 'branch', 'status')
        if source_issue.is_a?(Integer)
          entry['sourceIssue'] = source_issue
          entry['issue'] = destination['issue'] if destination['issue'].is_a?(Integer)
        end
        entry['evidenceKind'] = destination.dig('evidence', 'kind') if %w[satisfied inapplicable].include?(destination['status'])
        entry
      end
    end
    {'status' => audit.fetch('status'), 'historyErrorCount' => audit.fetch('historyErrors').size, 'destinations' => destinations}
  end

  def toolchain(xcode, swift)
    toolchain_summary(UndoKitToolchain.identity!(xcode, swift))
  end

  def toolchain_summary(identity)
    version, build, compiler = identity
    {'xcodeVersion' => version, 'xcodeBuild' => build,
     'swiftVersion' => compiler[/Apple Swift version ([\d.]+)/, 1]}
  end

  def checks(profile)
    local = LOCAL_CHECKS.map do |name, (kind, route, configuration, description)|
      entry(name, kind, route, configuration, description, 'repeatable')
    end
    manual = profile == 'recovery-patch' ? MANUAL_CHECKS.merge(RECOVERY_CHECKS) : MANUAL_CHECKS
    local + manual.map { |name, (kind, route, description)| entry(name, kind, route, 'Release', description, 'manual') } +
      [INTEL_WAIVER]
  end

  def entry(name, kind, route, configuration, description, classification)
    {'check' => name, 'kind' => kind, 'route' => route, 'configuration' => configuration,
     'description' => description, 'classification' => classification, 'required' => kind != 'advisory', 'status' => 'missing'}
  end
end
