require "./manifest"

module Packager
  # The files that `packager init` selects for a new project.
  module DefaultSelection
    FILES     = ["bin/**", "lib/**", "share/**", "assets/**"]
    DOCUMENTS = ["README.md", "LICENSE"]

    # Maps the documents found in *root* to `share/doc/NAME` in the package.
    #
    # Existing dependency mappings are kept. Mapping a document turns on `bundle`.
    def self.map_documents(manifest : Manifest, root : String) : Nil
      dependencies = manifest.dependencies
      DOCUMENTS.each do |document|
        # A mapping without its source would fail the build.
        next unless File.file?(File.join(root, document))
        destination = File.join("share/doc", manifest.name, document)
        # `share/**` already selects a file at the destination.
        next if File.exists?(File.join(root, destination))
        next if dependencies.files.any? { |mapping| mapping.source == document || mapping.destination == destination }
        dependencies.bundle = true
        dependencies.files << Manifest::Mapping.new(document, destination)
      end
    end
  end
end
