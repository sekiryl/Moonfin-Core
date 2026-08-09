#!/usr/bin/env ruby
# Wires the iOS playback stack into the Runner Xcode project:
#   - Adds ios/Runner/Playback/**/* sources to the Runner target
#
# iOS playback runs on media_kit (libmpv), whose native layer is entirely
# CocoaPods-managed (media_kit_libs_video pulls the xcframeworks; the PiP
# pixel-buffer bridge is applied by the Podfile post-install hook).
# No SPM packages are required on iOS.
#
# Idempotent. Run after project regeneration or when Playback/ files change.
require 'xcodeproj'

project_dir = File.expand_path(File.join(__dir__, '..'))
project_path = File.join(project_dir, 'Runner.xcodeproj')
project = Xcodeproj::Project.open(project_path)
target = project.targets.find { |t| t.name == 'Runner' } or abort('Runner target not found')

playback_group = project.main_group.find_subpath('Runner/Playback', true)
playback_group.set_source_tree('SOURCE_ROOT')
playback_group.set_path('Runner/Playback')

source_exts = %w[.swift .c .m .mm]
abs_files = Dir.glob(File.join(project_dir, 'Runner/Playback/**/*'))
  .select { |f| source_exts.include?(File.extname(f)) }.sort

basenames = abs_files.map { |f| File.basename(f) }

# Drop stale references for files that no longer exist on disk so the build
# doesn't fail on a missing input.
playback_root = File.join(project_dir, 'Runner/Playback')
project.files.select do |f|
  next true if basenames.include?(File.basename(f.path.to_s))
  begin
    path = f.real_path.to_s
    path.start_with?(playback_root) && !File.exist?(path)
  rescue StandardError
    false
  end
end.each do |f|
  f.referrers.grep(Xcodeproj::Project::Object::PBXBuildFile).each(&:remove_from_project)
  f.remove_from_project
end

abs_files.each do |abs|
  basename = File.basename(abs)
  # Skip files already referenced in the project to stay idempotent across
  # repeated runs. Adding a second reference for the same file corrupts
  # Xcode's internal group array and breaks SPM resolution.
  next if project.files.any? { |f| File.basename(f.path.to_s) == basename }
  ref = playback_group.new_reference(abs)
  target.add_file_references([ref]) unless File.extname(abs) == '.h'
  puts "added source: #{basename}"
end

# --- Remove Aether source files and SPM packages ---
# The committed project.pbxproj includes AetherPlayerWrapper.swift,
# AetherVideoChannel.swift, AetherEngine, and libass from the original setup.
# iOS now uses media_kit, so all of these must be removed.

aether_source_names = %w[
  AetherPlayerWrapper.swift
  AetherVideoChannel.swift
  NowPlayingController.swift
  AssRenderer.swift
  SubtitleOverlay.swift
  SubtitleFontLocator.swift
  PlayerTypes.swift
]

project.files.select { |f| aether_source_names.include?(File.basename(f.path.to_s)) }.each do |f|
  f.referrers.grep(Xcodeproj::Project::Object::PBXBuildFile).each(&:remove_from_project)
  f.remove_from_project
  puts "removed Aether source: #{File.basename(f.path.to_s)}"
end

%w[AetherEngine libass].each do |product_name|
  pkg = project.root_object.package_references.find do |p|
    next false unless p.respond_to?(:repositoryURL)
    name = File.basename(p.repositoryURL.to_s.chomp('/'), '.git')
    name == product_name || name == 'libass-build'
  end || project.root_object.package_references.find do |p|
    p.is_a?(Xcodeproj::Project::Object::XCLocalSwiftPackageReference) &&
      File.basename(p.relative_path.to_s) == product_name
  end
  next unless pkg
  target.package_product_dependencies.dup.each do |d|
    next unless d.package&.uuid == pkg.uuid
    d.referrers.grep(Xcodeproj::Project::Object::PBXBuildFile).each(&:remove_from_project)
    target.package_product_dependencies.delete(d)
    d.remove_from_project
  end
  project.root_object.package_references.delete(pkg)
  pkg.remove_from_project
  puts "removed SPM package: #{product_name}"
end

target.build_configurations.each do |config|
  config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '16.0'
end

project.build_configurations.each do |config|
  config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '16.0'
end

project.save
puts 'saved project'
