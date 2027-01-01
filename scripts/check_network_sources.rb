#!/usr/bin/env ruby
# Compile the two network targets without generating an Xcode project, linking,
# or accessing signing identities. The local Xcode check also verifies embedding.
require "tmpdir"
require "yaml"

Dir.chdir(File.expand_path("..", __dir__))
base = YAML.safe_load(File.read("project.yml"))
network = YAML.safe_load(File.read("project-network.yml")).fetch("targets")
version = base.fetch("options").fetch("deploymentTarget").fetch("macOS")
target = "#{`uname -m`.strip}-apple-macosx#{version}"
host = base.fetch("targets").fetch("PortPilot").fetch("sources").flat_map do |entry|
  Dir.glob(File.join(entry.fetch("path"), "**", "*.swift"))
end

Dir.mktmpdir("portpilot-compile-") do |tmp|
  %w[PortPilotFilter PortPilot].each do |name|
    spec = network.fetch(name)
    sources = spec.fetch("sources")
    flags = []
    if name == "PortPilot"
      sources = host + sources
      conditions = spec.fetch("settings").fetch("base").fetch("SWIFT_ACTIVE_COMPILATION_CONDITIONS")
      abort "Network controls disabled" unless conditions.split.include?("PORTPILOT_NETWORK_FILTER")
      flags = %w[-parse-as-library -D PORTPILOT_NETWORK_FILTER]
    end
    puts "Compiling #{name} (#{sources.length} files)"
    system("xcrun", "swiftc", "-swift-version", "5", "-target", target, "-module-name", name,
           "-whole-module-optimization", "-emit-object", *flags, *sources,
           "-o", File.join(tmp, "#{name}.o")) || abort("Failed to compile #{name}")
  end
end
