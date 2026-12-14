# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require "fileutils"
require "optparse"
require "open3"
require "tmpdir"
require "tempfile"
require "json"
require "securerandom"
require "digest"
require "time"
require "rbconfig"
require_relative "build-support"
require_relative "standard-simulator"
require_relative "consumer/simulator-lifecycle"

Options = Struct.new(:route, :platform, :configuration, :installation, :keep, :source_root, :api_baseline, keyword_init: true)
options = Options.new(route: "package", platform: "macos", configuration: "Debug", installation: "embedded", keep: false)
OptionParser.new do |parser|
  parser.banner = "Usage: scripts/check-consumer.sh [options]"
  parser.on("--route ROUTE", %w[package native both], "package, native, or both (default package)") { |v| options.route = v }
  parser.on("--platform PLATFORM", %w[macos ios-simulator both], "macos, ios-simulator, or both (default macos)") { |v| options.platform = v }
  parser.on("--configuration CONFIG", %w[Debug Release], "Debug or Release (default Debug)") { |v| options.configuration = v }
  parser.on("--installation MODE", %w[embedded shared-macos both], "embedded, shared-macos, or both (default embedded)") { |v| options.installation = v }
  parser.on("--source-root PATH", "Build this source checkout with the current runner") { |v| options.source_root = File.expand_path(v) }
  parser.on("--api-baseline PATH", "Compare against this extracted API inventory directory") { |v| options.api_baseline = File.expand_path(v) }
  parser.on("--keep", "retain generated projects, builds, stores, and reports") { options.keep = true }
  parser.on("-h", "--help") { puts parser; exit 0 }
end.parse!
abort "--installation shared-macos requires --platform macos or both" if options.installation == "shared-macos" && options.platform == "ios-simulator"
abort "--installation both requires --platform macos or both" if options.installation == "both" && options.platform == "ios-simulator"
installation_names = options.installation == "both" ? %w[embedded shared-macos] : [options.installation]

ROOT = options.source_root || File.expand_path("..", __dir__)
API_BASELINE = options.api_baseline || File.join(ROOT, "docs", "maintenance", "api-baseline")
FIXTURE = File.join(__dir__, "consumer", "HostFixture.swift")
route_names = options.route == "both" ? %w[package native] : [options.route]
platform_names = options.platform == "both" ? %w[macos ios-simulator] : [options.platform]
toolchain = `xcodebuild -version 2>&1`.lines.map(&:strip).join("; ")
swift = `swift --version 2>&1`.lines.first.to_s.strip
puts "Consumer evidence setup: #{toolchain}; #{swift}; configuration=#{options.configuration}"
puts "Runner architecture: #{`uname -m`.strip}"

def sha256(path)
  Digest::SHA256.file(path).hexdigest
end

def artifact_hashes(resources, product_root)
  model_dir = File.dirname(resources.fetch("model"))
  model_files = Dir.glob(File.join(model_dir, "*.mom"))
  raise "compiled model version file is missing under #{model_dir}" if model_files.empty?
  privacy = resources.fetch("privacyManifest")
  runtime = Dir.glob(File.join(product_root, "**", "UndoKit.framework", "UndoKit"))
    .find { |path| File.file?(path) }
  runtime ||= Dir.glob(File.join(product_root, "**", "libUndoKit.dylib")).find { |path| File.file?(path) }
  hashes = {"privacyManifestSHA256" => sha256(privacy),
            "compiledModelFiles" => model_files.to_h { |path| [File.basename(path), sha256(path)] }}
  hashes["runtimeBinarySHA256"] = sha256(runtime) if runtime
  hashes
end

def verify_runtime_identity!(report)
  unless report["sharedUndoKitTypeIdentity"] == true &&
         report["undoKitLoadedImages"].is_a?(Array) && report["undoKitLoadedImages"].length == 1
    raise "consumer report did not prove one shared UndoKit runtime identity: #{report}"
  end
end

def run!(*command, env: {}, label: nil)
  puts "  #{label || command.join(' ')}"
  output, status = Open3.capture2e(env, *command)
  unless status.success?
    # Xcode failures such as plugin validation need not contain "error:".
    # Preserve the complete failed command output in CI, where temporary files
    # disappear with the runner and filtered diagnostics can hide the cause.
    warn output
    log = File.join(Dir.tmpdir, "undokit-consumer-last-failure.log")
    File.write(log, output)
    warn "Full command output: #{log}"
    if command[1, 2] == ["simctl", "launch"]
      simulator_id = command[3] == "--terminate-running-process" ? command[4] : command[3]
      simulator_log = Open3.capture2e("xcrun", "simctl", "spawn", simulator_id, "log", "show", "--last", "5m",
                                      "--style", "compact", "--predicate", "process == 'Consumer'").first
      File.write(File.join($consumer_temporary, "simulator-launch.log"), simulator_log)
    end
    if $consumer_keep
      failed_evidence = File.join(UndoKitBuild.directory("Consumers"), "failed-#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}-#{SecureRandom.hex(3)}")
      FileUtils.cp_r($consumer_temporary, failed_evidence)
      warn "Failed consumer artifacts and reports retained: #{failed_evidence}"
    end
    raise "command failed (#{status.exitstatus}): #{command.join(' ')}"
  end
  puts output.lines.last(12).join unless output.empty?
  output
end

def verify_resources!(product_root, route)
  plist_object = ->(path) do
    json, status = Open3.capture2("plutil", "-convert", "json", "-o", "-", path)
    raise "could not parse plist resource #{path}" unless status.success?
    JSON.parse(json)
  end
  source_manifest = plist_object.call(File.join(ROOT, "UndoKitPersistence", "Resources", "PrivacyInfo.xcprivacy"))
  model_candidates = Dir.glob(File.join(product_root, "**", "History.momd", "VersionInfo.plist"))
  model = model_candidates.find do |path|
    route == "native" ? path.include?("UndoKit.framework/") : path.include?("UndoKit_UndoKitPersistence.bundle/")
  end
  raise "installed compiled History model not found for #{route} under #{product_root}" unless model
  %w[HistoryV1 HistoryV2].each do |version|
    raise "installed #{version} is missing from #{route}" unless File.file?(File.join(File.dirname(model), "#{version}.mom"))
  end
  privacy_candidates = Dir.glob(File.join(product_root, "**", "PrivacyInfo.xcprivacy"))
  privacy = privacy_candidates.find do |path|
    route == "native" ? path.include?("UndoKit.framework/") : path.include?("UndoKit_UndoKitPersistence.bundle/")
  end
  raise "installed privacy manifest not found for #{route} under #{product_root}" unless privacy
  raise "installed privacy manifest differs from the source declaration: #{privacy}" unless plist_object.call(privacy) == source_manifest
  {"model" => model, "privacyManifest" => privacy}
end

def verify_public_surface!(products, route, platform, module_cache, configuration)
  script = File.join(__dir__, "consumer", "check-public-surface.rb")
  search_flag = route == "native" ? "-F" : "-I"
  architecture = platform == "ios-simulator" ? "arm64" : `uname -m`.strip
  baseline = File.join(API_BASELINE, "#{platform}.tsv")
  verify = lambda do |path|
    run!(RbConfig.ruby, script, platform, search_flag, products, architecture, "--check-api-inventory", path,
         env: {"CLANG_MODULE_CACHE_PATH" => module_cache}, label: "Public Swift surface: #{route} #{platform}")
  end
  return verify.call(baseline) unless route == "package" && configuration == "Debug"

  # SwiftPM defines DEBUG for the three controlled failure demonstrations.
  extra = File.join(File.dirname(baseline), "package-debug.tsv")
  Tempfile.create("undokit-debug-api-") do |combined|
    combined.write((File.readlines(baseline) + File.readlines(extra)).sort.join)
    combined.flush
    verify.call(combined.path)
  end
end

def verify_macho!(app, platform)
  ios = platform == "ios-simulator"
  expected_platform = ios ? "IOSSIMULATOR" : "MACOS"
  expected_rpath = ios ? "@executable_path/Frameworks" : "@executable_path/../Frameworks"
  floor = ios ? [17, 0] : [14, 0]
  app_binary = ios ? File.join(app, "Consumer") : File.join(app, "Contents", "MacOS", "Consumer")
  framework = ios ? File.join(app, "Frameworks", "UndoKit.framework") : File.join(app, "Contents", "Frameworks", "UndoKit.framework")
  framework_binary = File.join(framework, "UndoKit")
  raise "prelaunch check failed: embedded UndoKit.framework runtime missing at #{framework_binary}" unless File.file?(framework_binary)
  raise "prelaunch check failed: consumer executable missing at #{app_binary}" unless File.file?(app_binary)

  rpaths, status = Open3.capture2("otool", "-l", app_binary)
  raise "prelaunch check failed: otool could not inspect #{app_binary}" unless status.success?
  found = rpaths.lines.each_cons(3).any? do |lines|
    lines[0].include?("LC_RPATH") && lines[2].include?("path #{expected_rpath} ")
  end
  raise "prelaunch check failed: #{app_binary} lacks LC_RPATH #{expected_rpath}" unless found

  inspect_build = lambda do |binary, arch|
    output, build_status = Open3.capture2("xcrun", "vtool", "-arch", arch, "-show-build", binary)
    raise "prelaunch check failed: vtool could not inspect #{binary} (#{arch})" unless build_status.success?
    platform_line = output.lines.find { |line| line.match?(/platform\s*:?[ \t]+\S+/i) }
    minos_line = output.lines.find { |line| line.match?(/minos\s*:?[ \t]+\S+/i) }
    actual_platform = platform_line&.match(/platform\s*:?\s*(\S+)/i)&.captures&.first&.upcase&.gsub(/[^A-Z]/, "")
    version = minos_line&.match(/minos\s*:?\s*(\S+)/i)&.captures&.first
    actual_version = version&.scan(/\d+/)&.first(2)&.map(&:to_i)
    unless actual_platform == expected_platform && actual_version == floor
      raise "prelaunch check failed: #{binary} #{arch} build metadata platform=#{actual_platform.inspect} minos=#{version.inspect}; expected #{expected_platform} minos #{floor.join('.')}. vtool output: #{output.strip}"
    end
    {"architecture" => arch, "platform" => actual_platform, "minOS" => version}
  end
  metadata = {"consumer" => inspect_build.call(app_binary, "arm64"),
              "framework" => inspect_build.call(framework_binary, "arm64"),
              "runtimeFramework" => framework_binary, "requiredRunpath" => expected_rpath}
  puts "Prelaunch Mach-O gate passed: #{metadata.inspect}"
  metadata
end

def generated_project(directory, root, route, platform, configuration, framework_path = nil, run_id:)
  source_dir = File.join(directory, "Sources")
  app_sources = File.join(source_dir, "App")
  domain_sources = File.join(source_dir, "Domain")
  FileUtils.mkdir_p(app_sources)
  FileUtils.mkdir_p(domain_sources)
  FileUtils.cp(FIXTURE, File.join(app_sources, "HostFixture.swift"))
  FileUtils.cp(File.join(__dir__, "consumer", "DomainIdentity.swift"), File.join(domain_sources, "DomainIdentity.swift"))
  native = route == "native-framework"
  ios = platform == "ios-simulator"
  sdk = ios ? "iphoneos" : "macosx"
  product_ref = native ? "A00000000000000000000011" : "A00000000000000000000012"
  link_build = "A00000000000000000000021"
  embed_build = "A00000000000000000000022"
  package_ref = "A00000000000000000000031"
  package_dependency = "A00000000000000000000032"
  route_flags = native ? "NATIVE_FRAMEWORK" : ""
  framework_search_paths = native ? "(\"$(inherited)\", \"#{File.dirname(framework_path)}\", )" : "(\"$(inherited)\", )"
  runtime_path = ios ? "@executable_path/Frameworks" : "@executable_path/../Frameworks"
  runtime_paths = "(\"$(inherited)\", \"#{runtime_path}\", )"
  framework_groups = if native
    <<~PBX
      /* Begin PBXFileReference section */
      #{product_ref} /* UndoKit.framework */ = {isa = PBXFileReference; explicitFileType = wrapper.framework; path = "#{framework_path}"; sourceTree = "<absolute>"; };
      /* End PBXFileReference section */
      /* Begin PBXBuildFile section */
      #{link_build} /* UndoKit.framework in Frameworks */ = {isa = PBXBuildFile; fileRef = #{product_ref}; };
      #{embed_build} /* UndoKit.framework in Embed Frameworks */ = {isa = PBXBuildFile; fileRef = #{product_ref}; settings = {ATTRIBUTES = (CodeSignOnCopy, RemoveHeadersOnCopy, ); }; };
      /* End PBXBuildFile section */
    PBX
  else
    <<~PBX
      /* Begin PBXBuildFile section */
      #{link_build} /* UndoKit in Frameworks */ = {isa = PBXBuildFile; productRef = #{package_dependency}; };
      #{embed_build} /* UndoKit in Embed Frameworks */ = {isa = PBXBuildFile; productRef = #{package_dependency}; settings = {ATTRIBUTES = (CodeSignOnCopy, ); }; };
      /* End PBXBuildFile section */
      /* Begin XCBuildConfiguration product section */
      #{package_ref} /* XCLocalSwiftPackageReference "." */ = {isa = XCLocalSwiftPackageReference; relativePath = "#{root}"; };
      #{package_dependency} /* XCSwiftPackageProductDependency */ = {isa = XCSwiftPackageProductDependency; package = #{package_ref}; productName = UndoKit; };
      /* End XCBuildConfiguration product section */
    PBX
  end
  product_settings = native ? "" : "packageProductDependencies = (#{package_dependency}, );"
  package_link = native ? "" : "#{package_ref},"
  framework_file_list = native ? "#{product_ref} /* UndoKit.framework */," : ""
  domain_link = "A00000000000000000000024"
  domain_embed = "A00000000000000000000025"
  domain_framework_ref = "A00000000000000000000015"
  domain_product_ref = "A00000000000000000000015"
  domain_framework_search = native ? File.dirname(framework_path) : "$(BUILT_PRODUCTS_DIR)"
  package_domain = native ? "" : "packageProductDependencies = (#{package_dependency}, );"
  domain_link_build = "A00000000000000000000027"
  app_dependency = "A00000000000000000000035"
  app_proxy = "A00000000000000000000036"
  embed_phase = <<~PBX
    A00000000000000000000042 = {isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = ""; dstSubfolderSpec = 10; files = (#{embed_build} /* UndoKit in Embed Frameworks */, #{domain_embed} /* ConsumerDomain in Embed Frameworks */, ); name = "Embed Frameworks"; runOnlyForDeploymentPostprocessing = 0; };
  PBX
  project = <<~PBX
    // !$*UTF8*$!
    {
    archiveVersion = 1; classes = {}; objectVersion = 60;
    objects = {
    #{framework_groups}
    A00000000000000000000001 = {isa = PBXProject; attributes = {LastUpgradeCheck = 2700; }; buildConfigurationList = A00000000000000000000051; compatibilityVersion = "Xcode 14.0"; mainGroup = A00000000000000000000002; packageReferences = (#{package_link}); productRefGroup = A00000000000000000000003; projectDirPath = ""; projectRoot = ""; targets = (A00000000000000000000010, A00000000000000000000014, ); };
    A00000000000000000000002 = {isa = PBXGroup; children = (A00000000000000000000005, A00000000000000000000006, A00000000000000000000003, #{framework_file_list}); sourceTree = "<group>"; };
    A00000000000000000000003 = {isa = PBXGroup; children = (A00000000000000000000013, #{domain_product_ref} /* ConsumerDomain.framework */, ); name = Products; sourceTree = "<group>"; };
    A00000000000000000000004 = {isa = PBXGroup; children = (A00000000000000000000005, A00000000000000000000006, ); path = Sources; sourceTree = "<group>"; };
    A00000000000000000000005 = {isa = PBXFileSystemSynchronizedRootGroup; path = Sources/App; sourceTree = "<group>"; };
    A00000000000000000000006 = {isa = PBXFileSystemSynchronizedRootGroup; path = Sources/Domain; sourceTree = "<group>"; };
    A00000000000000000000013 = {isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = Consumer.app; sourceTree = BUILT_PRODUCTS_DIR; };
    A00000000000000000000010 = {isa = PBXNativeTarget; buildConfigurationList = A00000000000000000000052; buildPhases = (A00000000000000000000040, A00000000000000000000041, A00000000000000000000042, A00000000000000000000043, ); buildRules = (); dependencies = (#{app_dependency}, ); fileSystemSynchronizedGroups = (A00000000000000000000005, ); name = Consumer; #{product_settings} productName = Consumer; productReference = A00000000000000000000013; productType = "com.apple.product-type.application"; };
    A00000000000000000000040 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
    A00000000000000000000041 = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (#{link_build} /* UndoKit in Frameworks */, A00000000000000000000026 /* ConsumerDomain in Frameworks */, ); runOnlyForDeploymentPostprocessing = 0; };
    #{embed_phase}
    A00000000000000000000043 = {isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
    A00000000000000000000014 = {isa = PBXNativeTarget; buildConfigurationList = A00000000000000000000057; buildPhases = (A00000000000000000000044, A00000000000000000000045, ); buildRules = (); dependencies = (); fileSystemSynchronizedGroups = (A00000000000000000000006, ); name = ConsumerDomain; #{package_domain} productName = ConsumerDomain; productReference = #{domain_product_ref}; productType = "com.apple.product-type.framework"; };
    A00000000000000000000044 = {isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
    A00000000000000000000045 = {isa = PBXFrameworksBuildPhase; buildActionMask = 2147483647; files = (#{domain_link_build} /* UndoKit in Frameworks */, ); runOnlyForDeploymentPostprocessing = 0; };
    A00000000000000000000026 = {isa = PBXBuildFile; fileRef = #{domain_framework_ref}; };
    #{domain_link_build} = {isa = PBXBuildFile; #{native ? "fileRef = #{product_ref};" : "productRef = #{package_dependency};"} };
    #{domain_embed} = {isa = PBXBuildFile; fileRef = #{domain_framework_ref}; settings = {ATTRIBUTES = (CodeSignOnCopy, RemoveHeadersOnCopy, ); }; };
    #{domain_product_ref} = {isa = PBXFileReference; explicitFileType = wrapper.framework; includeInIndex = 0; path = ConsumerDomain.framework; sourceTree = BUILT_PRODUCTS_DIR; };
    A00000000000000000000057 = {isa = XCConfigurationList; buildConfigurations = (A00000000000000000000064, A00000000000000000000065, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
    A00000000000000000000064 = {isa = XCBuildConfiguration; buildSettings = {CODE_SIGNING_ALLOWED = YES; CODE_SIGN_IDENTITY = "-"; DEFINES_MODULE = YES; DYLIB_INSTALL_NAME_BASE = "@rpath"; FRAMEWORK_SEARCH_PATHS = ("$(inherited)", "#{domain_framework_search}", ); GENERATE_INFOPLIST_FILE = YES; INSTALL_PATH = "@rpath"; IPHONEOS_DEPLOYMENT_TARGET = 17.0; MACOSX_DEPLOYMENT_TARGET = 14.0; PRODUCT_BUNDLE_IDENTIFIER = "org.foliosuite.undokit.consumer.domain.#{platform.gsub('-', '')}"; PRODUCT_NAME = ConsumerDomain; SKIP_INSTALL = YES; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "$(inherited) #{route_flags}"; SWIFT_VERSION = 6.0; TARGETED_DEVICE_FAMILY = "1,2"; }; name = Debug; };
    A00000000000000000000065 = {isa = XCBuildConfiguration; buildSettings = {CODE_SIGNING_ALLOWED = YES; CODE_SIGN_IDENTITY = "-"; DEFINES_MODULE = YES; DYLIB_INSTALL_NAME_BASE = "@rpath"; FRAMEWORK_SEARCH_PATHS = ("$(inherited)", "#{domain_framework_search}", ); GENERATE_INFOPLIST_FILE = YES; INSTALL_PATH = "@rpath"; IPHONEOS_DEPLOYMENT_TARGET = 17.0; MACOSX_DEPLOYMENT_TARGET = 14.0; PRODUCT_BUNDLE_IDENTIFIER = "org.foliosuite.undokit.consumer.domain.#{platform.gsub('-', '')}"; PRODUCT_NAME = ConsumerDomain; SKIP_INSTALL = YES; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "$(inherited) #{route_flags}"; SWIFT_VERSION = 6.0; TARGETED_DEVICE_FAMILY = "1,2"; }; name = Release; };
    #{app_proxy} = {isa = PBXContainerItemProxy; containerPortal = A00000000000000000000001; proxyType = 1; remoteGlobalIDString = A00000000000000000000014; remoteInfo = ConsumerDomain; };
    #{app_dependency} = {isa = PBXTargetDependency; target = A00000000000000000000014; targetProxy = #{app_proxy}; };
    A00000000000000000000051 = {isa = XCConfigurationList; buildConfigurations = (A00000000000000000000060, A00000000000000000000061, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
    A00000000000000000000052 = {isa = XCConfigurationList; buildConfigurations = (A00000000000000000000062, A00000000000000000000063, ); defaultConfigurationIsVisible = 0; defaultConfigurationName = Debug; };
    A00000000000000000000060 = {isa = XCBuildConfiguration; buildSettings = {SDKROOT = #{sdk}; SWIFT_VERSION = 6.0; }; name = Debug; };
    A00000000000000000000061 = {isa = XCBuildConfiguration; buildSettings = {SDKROOT = #{sdk}; SWIFT_VERSION = 6.0; }; name = Release; };
    A00000000000000000000062 = {isa = XCBuildConfiguration; buildSettings = {CODE_SIGNING_ALLOWED = YES; CODE_SIGN_IDENTITY = "-"; FRAMEWORK_SEARCH_PATHS = #{framework_search_paths}; GENERATE_INFOPLIST_FILE = YES; IPHONEOS_DEPLOYMENT_TARGET = 17.0; LD_RUNPATH_SEARCH_PATHS = #{runtime_paths}; MACOSX_DEPLOYMENT_TARGET = 14.0; PRODUCT_BUNDLE_IDENTIFIER = "org.foliosuite.undokit.consumer.#{route == 'native-framework' ? 'nativeframework' : 'package'}.#{platform.gsub('-', '')}.#{run_id}"; PRODUCT_NAME = Consumer; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "$(inherited) CONSUMER_APP #{route_flags}"; SWIFT_VERSION = 6.0; TARGETED_DEVICE_FAMILY = "1,2"; }; name = Debug; };
    A00000000000000000000063 = {isa = XCBuildConfiguration; buildSettings = {CODE_SIGNING_ALLOWED = YES; CODE_SIGN_IDENTITY = "-"; FRAMEWORK_SEARCH_PATHS = #{framework_search_paths}; GENERATE_INFOPLIST_FILE = YES; IPHONEOS_DEPLOYMENT_TARGET = 17.0; LD_RUNPATH_SEARCH_PATHS = #{runtime_paths}; MACOSX_DEPLOYMENT_TARGET = 14.0; PRODUCT_BUNDLE_IDENTIFIER = "org.foliosuite.undokit.consumer.#{route == 'native-framework' ? 'nativeframework' : 'package'}.#{platform.gsub('-', '')}.#{run_id}"; PRODUCT_NAME = Consumer; SWIFT_ACTIVE_COMPILATION_CONDITIONS = "$(inherited) CONSUMER_APP #{route_flags}"; SWIFT_VERSION = 6.0; TARGETED_DEVICE_FAMILY = "1,2"; }; name = Release; };
    };
    rootObject = A00000000000000000000001;
    }
  PBX
  path = File.join(directory, "Consumer.xcodeproj")
  FileUtils.mkdir_p(path)
  File.write(File.join(path, "project.pbxproj"), project)
  File.write(File.join(path, "Package.resolved"), "") unless native
  path
end

temporary_parent = UndoKitBuild.directory("Consumers")
FileUtils.mkdir_p(temporary_parent)
# Reuse build databases across runs/worktrees; serialize their mutation.
consumer_lock = File.open(File.join(temporary_parent, "build.lock"), File::RDWR | File::CREAT, 0o600)
consumer_lock.flock(File::LOCK_EX)
build_root = UndoKitBuild.directory("Consumers", "Build")
at_exit { consumer_lock.close }
Dir.mktmpdir("undokit-consumer-", temporary_parent) do |temporary|
  $consumer_temporary = temporary
  $consumer_keep = options.keep
  evidence_root = File.join(temporary, "host-data")
  FileUtils.mkdir_p(evidence_root)
  source_commit = Open3.capture2("git", "rev-parse", "HEAD", chdir: ROOT).first.strip
  dirty_paths = Open3.capture2("git", "status", "--short", "--untracked-files=all", chdir: ROOT).first.lines.map(&:strip)
  evidence = {
    "capturedAtUTC" => Time.now.utc.iso8601,
    "sourceCommit" => source_commit,
    "workingTreeDirtyPaths" => dirty_paths,
    "xcode" => toolchain,
    "swift" => swift,
    "macOS" => `sw_vers -productVersion`.strip,
    "hostArchitecture" => `uname -m`.strip,
    "configuration" => options.configuration,
    "runs" => []
  }
  selected_simulator = nil
  simulator_booted_here = false
  simulator_lifecycle = nil
  consumer_run_id = "#{Time.now.utc.strftime('%Y%m%d%H%M%S')}-#{SecureRandom.hex(4)}"
  simulator_evidence = []
  at_exit do
    simulator_evidence.each do |entry|
      system("xcrun", "simctl", "terminate", entry.fetch(:device), entry.fetch(:bundle), out: File::NULL, err: File::NULL)
      system("xcrun", "simctl", "uninstall", entry.fetch(:device), entry.fetch(:bundle), out: File::NULL, err: File::NULL)
      directory = entry.fetch(:directory)
      next unless File.directory?(directory)
      if options.keep
        retained = File.join(temporary_parent, "simulator-#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}-#{SecureRandom.uuid}")
        FileUtils.cp_r(directory, retained)
        puts "Retained simulator stores and reports: #{retained}"
      end
      # This exact UUID directory was allocated by this invocation, not a user container.
      FileUtils.rm_rf(directory)
    end
    if simulator_booted_here && selected_simulator
      simulator_lifecycle&.trace("cleanup shutdown; state ownership=invocation")
      system("xcrun", "simctl", "shutdown", selected_simulator["udid"], out: File::NULL, err: File::NULL)
    end
    if selected_simulator
      simulator_lifecycle&.trace("cleanup delete; state ownership=invocation")
      system("xcrun", "simctl", "delete", selected_simulator["udid"], out: File::NULL, err: File::NULL)
    end
  end

  route_names.each do |route|
    platform_names.each do |platform|
      app_route = route == "native" || platform == "ios-simulator"
      if platform == "ios-simulator" && !selected_simulator
        # The app install and lifecycle recovery below must never touch a user's
        # existing simulator or apps. This device belongs to this invocation.
        selected_simulator = UndoKitSimulator.standard(isolated: true)
        simulator_lifecycle = UndoKitSimulatorLifecycle.new(selected_simulator,
          command: ->(*arguments) { Open3.capture2e("xcrun", "simctl", *arguments) })
        puts "Selected simulator: #{selected_simulator.fetch('name')} / iOS #{selected_simulator.fetch('runtimeVersion')}"
      end
      scratch = File.join(temporary, "#{route}-#{platform}")
      FileUtils.mkdir_p(scratch)
      if !app_route
        consumer_package = File.join(scratch, "Package.swift")
        FileUtils.mkdir_p(File.join(scratch, "Sources", "Consumer"))
        FileUtils.cp(FIXTURE, File.join(scratch, "Sources", "Consumer", "main.swift"))
        File.write(consumer_package, <<~SWIFT)
          // swift-tools-version: 6.0
          import PackageDescription
          let package = Package(name: "UndoKitConsumer", platforms: [.macOS(.v14)],
            dependencies: [.package(name: "UndoKit", path: #{ROOT.to_json})],
            targets: [.executableTarget(name: "Consumer", dependencies: [.product(name: "UndoKit", package: "UndoKit")])],
            swiftLanguageModes: [.v6])
        SWIFT
        report = File.join(evidence_root, "#{route}-#{platform}-report.json")
        root = File.join(evidence_root, "#{route}-#{platform}-cli-host")
        FileUtils.mkdir_p(root)
        build = File.join(build_root, "Package")
        module_cache = File.join(build_root, "ModuleCache")
        run!("swift", "run", "--configuration", options.configuration.downcase, "--package-path", scratch,
             "--scratch-path", build, "Consumer", env: {"UNDOkit_CONSUMER_ROOT" => root, "UNDOkit_CONSUMER_REPORT" => report,
               "CLANG_MODULE_CACHE_PATH" => module_cache},
             label: "SwiftPM source consumer: #{platform} #{options.configuration}")
        products = run!("swift", "build", "--show-bin-path", "--configuration", options.configuration.downcase,
                        "--package-path", scratch, "--scratch-path", build, env: {"CLANG_MODULE_CACHE_PATH" => module_cache},
                        label: "Locate SwiftPM consumer build products").lines.last.strip
        verify_public_surface!(products, route, platform, module_cache, options.configuration)
        puts "Evidence: #{JSON.parse(File.read(report)).inspect}"
        resource_paths = verify_resources!(build, "package")
        puts "Installed source-package resources: #{resource_paths.inspect}"
        evidence["runs"] << {"route" => "source-package", "platform" => platform,
          "consumerReport" => JSON.parse(File.read(report)), "installedResources" => resource_paths,
          "artifactSHA256" => artifact_hashes(resource_paths, build)}
      end

      framework_path = nil
      if route == "native"
        derived = File.join(build_root, "Native")
        destination = platform == "ios-simulator" ? "generic/platform=iOS Simulator" : "generic/platform=macOS"
        command = ["xcodebuild", "-project", File.join(ROOT, "UndoKit.xcodeproj"), "-scheme", "UndoKit",
                   "-configuration", options.configuration, "-destination", destination,
                   "-derivedDataPath", derived, "-onlyUsePackageVersionsFromResolvedFile",
                   "ARCHS=arm64 x86_64", "ONLY_ACTIVE_ARCH=NO",
                   "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-", "CODE_SIGN_STYLE=Manual", "build"]
        # Hosted CI validates the reviewed dependency pin before this command;
        # it cannot accept Xcode's interactive unsigned-plugin approval prompt.
        command.insert(1, "-skipPackagePluginValidation") if ENV["GITHUB_ACTIONS"] == "true"
        run!(*command, label: "Native framework build: #{platform} universal").
          tap { |output| raise "expected native framework build output" if output.empty? }
        product_configuration = options.configuration + (platform == "ios-simulator" ? "-iphonesimulator" : "")
        framework_path = File.join(derived, "Build", "Products", product_configuration, "UndoKit.framework")
        raise "native framework missing under #{File.join(derived, 'Build', 'Products')}" unless framework_path && File.directory?(framework_path)
        architectures, lipo_status = Open3.capture2("lipo", "-archs", File.join(framework_path, "UndoKit"))
        raise "could not inspect native framework architectures" unless lipo_status.success?
        architectures = architectures.strip
        raise "native framework does not contain arm64 and x86_64: #{architectures}" unless %w[arm64 x86_64].all? { |arch| architectures.split.include?(arch) }
        puts "Native #{platform} framework architectures: #{architectures}; runtime evidence remains separate"
      end

      project = generated_project(scratch, ROOT, route == "native" ? "native-framework" : "source-package",
                                  platform, options.configuration, framework_path, run_id: consumer_run_id)
      # Both installations embed an UndoKit.framework, but only the native one contains the model.
      derived = File.join(build_root, "Host", route)
      destination = platform == "ios-simulator" ? "id=#{selected_simulator['udid']}" : "generic/platform=macOS"
      run!("xcodebuild", "-project", project, "-scheme", "Consumer", "-configuration", options.configuration,
           "-destination", destination, "-derivedDataPath", derived,
           "CODE_SIGNING_ALLOWED=YES", "CODE_SIGN_IDENTITY=-", "build",
           label: "Independent #{route} app build: #{platform} #{options.configuration}")
      product_configuration = options.configuration + (platform == "ios-simulator" ? "-iphonesimulator" : "")
      products = framework_path ? File.dirname(framework_path) : File.join(derived, "Build", "Products", product_configuration)
      verify_public_surface!(products, route, platform, File.join(build_root, "ModuleCache"), options.configuration)
      built_app = File.join(derived, "Build", "Products", product_configuration, "Consumer.app")
      raise "consumer app missing under #{File.join(derived, 'Build', 'Products')}" unless built_app && File.directory?(built_app)
      macho_evidence = verify_macho!(built_app, platform)
      selected_installations = platform == "ios-simulator" ? ["embedded"] : installation_names
      selected_installations.each do |installation|
      install_root = File.join(scratch, "Installations", installation)
      FileUtils.mkdir_p(install_root)
      app = File.join(install_root, "Consumer.app")
      FileUtils.cp_r(built_app, app)
      shared_runtime_root = nil
      runtime_environment = {}
      if installation == "shared-macos"
        shared_runtime_root = File.join(install_root, "SharedFrameworks")
        FileUtils.mkdir_p(shared_runtime_root)
        runtime = Dir.glob(File.join(app, "Contents", "Frameworks", "UndoKit.framework")).first ||
          Dir.glob(File.join(app, "Contents", "Frameworks", "libUndoKit.dylib")).first
        raise "shared macOS install cannot locate the built UndoKit runtime in #{app}" unless runtime && File.exist?(runtime)
        shared_runtime = File.join(shared_runtime_root, File.basename(runtime))
        FileUtils.mv(runtime, shared_runtime)
        if File.directory?(shared_runtime)
          run!("codesign", "--force", "--deep", "--sign", "-", shared_runtime, label: "Ad-hoc sign shared UndoKit framework for local execution")
          runtime_environment["DYLD_FRAMEWORK_PATH"] = shared_runtime_root
        else
          run!("codesign", "--force", "--sign", "-", shared_runtime, label: "Ad-hoc sign shared UndoKit package runtime for local execution")
          runtime_environment["DYLD_LIBRARY_PATH"] = shared_runtime_root
        end
        run!("codesign", "--force", "--deep", "--sign", "-", app, label: "Ad-hoc sign relocated local consumer app")
      end
      resource_paths = shared_runtime_root && route == "native" && File.directory?(File.join(shared_runtime_root, "UndoKit.framework")) ?
        verify_resources!(shared_runtime_root, "native") : verify_resources!(app, route)
      puts "Installed #{route} resources: #{resource_paths.inspect}"
      bundle_id = "org.foliosuite.undokit.consumer.#{route == 'native' ? 'nativeframework' : 'package'}.#{platform.gsub('-', '')}.#{consumer_run_id}"
      if platform == "ios-simulator"
        simulator_lifecycle.trace("before boot")
        booted = JSON.parse(run!("xcrun", "simctl", "list", "devices", "booted", "--json")).fetch("devices").values.flatten
        unless booted.any? { |entry| entry["udid"] == selected_simulator["udid"] }
          run!("xcrun", "simctl", "boot", selected_simulator["udid"])
          simulator_booted_here = true
        end
        run!("xcrun", "simctl", "bootstatus", selected_simulator["udid"], "-b")
        simulator_lifecycle.install(app)
        simulator_lifecycle.trace("installed")
        container = run!("xcrun", "simctl", "get_app_container", selected_simulator["udid"], bundle_id, "data").strip
        evidence_route = route == "native" ? "native-framework" : "source-package"
        # Every installed launch gets fresh stores and reports, including reused devices.
        evidence_directory = File.join(container, "Library", "Application Support",
                                       "UndoKitConsumerEvidence-#{evidence_route}-#{SecureRandom.uuid}")
        simulator_evidence << {device: selected_simulator["udid"], bundle: bundle_id, directory: evidence_directory}
        run!("xcrun", "simctl", "launch", "--terminate-running-process", selected_simulator["udid"], bundle_id,
             env: {"SIMCTL_CHILD_UNDOkit_CONSUMER_ROOT" => evidence_directory})
        report_path = nil
        60.times do
          candidate = File.join(evidence_directory, "ConsumerReport.json")
          failure = File.join(evidence_directory, "ConsumerFailure.txt")
          raise "simulator consumer failed: #{File.read(failure)}" if File.file?(failure)
          if File.file?(candidate)
            report_path = candidate
            break
          end
          sleep 1
        end
        raise "simulator app produced no consumer report" unless report_path
        report = JSON.parse(File.read(report_path))
        verify_runtime_identity!(report)
        FileUtils.cp(report_path, File.join(evidence_root, "#{route}-#{platform}-report.json"))
      else
        evidence_route = route == "native" ? "native-framework" : "source-package"
        root = File.join(evidence_root, "#{route}-#{platform}-#{installation}-host")
        FileUtils.mkdir_p(root)
        run!(File.join(app, "Contents", "MacOS", "Consumer"), env: runtime_environment.merge("UNDOkit_CONSUMER_ROOT" => root),
             label: "Run independent macOS #{route} consumer")
        report_file = File.join(root, "ConsumerReport.json")
        raise "macOS consumer report missing at #{report_file}" unless File.file?(report_file)
        report = JSON.parse(File.read(report_file))
        raise "consumer report did not prove durable grouped behavior: #{report}" unless report["hostValue"] == "alpha-beta" && report["receiptCount"] == 3 && report["appliedMembers"] == 6 && report["bundledModelLoaded"]
        verify_runtime_identity!(report)
        if shared_runtime_root && !report.fetch("undoKitLoadedImages").first.start_with?(shared_runtime_root)
          raise "shared-macOS consumer loaded UndoKit from outside the host-managed location: #{report['undoKitLoadedImages'].inspect}"
        end
        FileUtils.cp(report_file, File.join(evidence_root, "#{route}-#{platform}-#{installation}-report.json"))
        puts "Evidence: #{report.inspect}"
      end
      if platform == "ios-simulator"
        raise "consumer report did not prove the expected durable grouped behavior: #{report}" unless report["hostValue"] == "alpha-beta" && report["receiptCount"] == 3 && report["appliedMembers"] == 6 && report["bundledModelLoaded"] && report["processArchitecture"]
        puts "Evidence: #{report.inspect}"
        puts "Simulator runtime: #{selected_simulator['runtimeIdentifier']} #{selected_simulator['runtimeVersion']}"
      end
      evidence["runs"] << {"route" => route == "native" ? "native-framework" : "source-package",
        "platform" => platform, "installation" => installation, "consumerReport" => report, "installedResources" => resource_paths,
        "artifactSHA256" => artifact_hashes(resource_paths, app).merge(
          sharedRuntimeBinarySHA256: shared_runtime_root && sha256(Dir.glob(File.join(shared_runtime_root, "UndoKit.framework", "UndoKit")).first || File.join(shared_runtime_root, "libUndoKit.dylib")),
          sharedRuntimePath: shared_runtime_root && (Dir.glob(File.join(shared_runtime_root, "UndoKit.framework")).first || Dir.glob(File.join(shared_runtime_root, "libUndoKit.dylib")).first)),
        "prelaunchMachO" => macho_evidence,
        "simulator" => selected_simulator && platform == "ios-simulator" ? selected_simulator : nil}
      end
    end
  end

  evidence_json = JSON.pretty_generate(evidence)
  File.write(File.join(temporary, "ConsumerEvidence.json"), evidence_json + "\n")
  puts "ConsumerEvidence.json summary (also retained when --keep is omitted):\n#{evidence_json}"

  if options.keep
    destination = File.join(temporary_parent, "kept-#{Time.now.utc.strftime('%Y%m%dT%H%M%SZ')}-#{SecureRandom.hex(3)}")
    FileUtils.cp_r(temporary, destination)
    puts "Retained consumer evidence: #{destination}"
  else
    puts "Consumer harness passed; temporary stores/projects removed; shared build cache retained at #{build_root}"
  end
end
