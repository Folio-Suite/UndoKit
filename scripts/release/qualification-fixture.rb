# SPDX-FileCopyrightText: 2026 the Folio Project
# SPDX-License-Identifier: MIT

require 'open3'
require_relative 'fixture'

module QualificationFixture
  include CandidateFixture

  QUALIFY = File.join(__dir__, 'qualify.rb')

  def qualification_fixture(directory)
    options = fixture(directory)
    system('git', '-C', options.fetch(:source), 'branch', '-m', 'main', exception: true)
    yield options if block_given?
    artifacts(options)
    environment = boundary_tools(directory)
    arguments = options.reject { |key, _| key == :branch }.flat_map { |key, value| ["--#{key.to_s.tr('_', '-')}", value] }
    output, status = Open3.capture2e(environment, RbConfig.ruby, File.join(__dir__, 'candidate.rb'), 'prepare', *arguments)
    assert status.success?, output
    candidate = options.fetch(:output)
    manifest = File.join(candidate, 'manifest.json')
    options.merge(candidate: candidate, manifest_sha256: Digest::SHA256.file(manifest).hexdigest,
                  branch: options.fetch(:branch, 'main'), output: File.join(directory, 'qualification'), environment: environment)
  end

  def qualify_command(options, *arguments)
    flags = options.slice(:source, :branch, :candidate, :manifest_sha256, :output)
                   .flat_map { |key, value| ["--#{key.to_s.tr('_', '-')}", value] }
    Open3.capture3(options.fetch(:environment), RbConfig.ruby, QUALIFY, *flags, *arguments)
  end

  def qualification_report(options)
    JSON.parse(File.read(File.join(options.fetch(:output), 'qualification.json')))
  end
end
