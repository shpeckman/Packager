require "../manifest/manifest"

module Packager
  # The files that `packager init` selects for a new project.
  module DefaultSelection
    FILES     = ["bin/**", "lib/**", "share/**", "assets/**"]
    DOCUMENTS = ["README.md", "LICENSE"]

    # What the package already has at the path meant for a document.
    private enum Target
      Free
      Supplied
      Blocked
    end

    # Maps the documents found in *root* to `share/doc/NAME` in the package.
    #
    # Existing dependency mappings are kept. A document that the package already
    # has there is skipped, and one that cannot be placed there is selected at the
    # package root instead. Mapping a document turns on `bundle`.
    def self.map_documents(manifest : Manifest, root : String) : Nil
      dependencies = manifest.dependencies
      prompted = dependencies.files.dup
      DOCUMENTS.each do |document|
        next unless File.exists?(File.join(root, document))
        next if prompted.any? { |mapping| normalize(mapping.source) == document }
        destination = File.join("share/doc", manifest.name, document)
        case target(destination, prompted, root)
        in .supplied? then next
        in .blocked?  then manifest.files << document
        in .free?
          dependencies.bundle = true
          dependencies.files << Manifest::Mapping.new(document, destination)
        end
      end
    end

    private def self.target(destination : String, mappings : Array(Manifest::Mapping), root : String) : Target
      # `share/**` selects what the project has at the same path.
      targets = [probe(root, destination)]
      mappings.each do |mapping|
        source = File.expand_path(mapping.source, root)
        parent = mapping.destination
        if parent == destination
          targets << (File.exists?(source) ? Target::Supplied : Target::Free)
        elsif rest = destination.lchop?("#{parent}/")
          targets << probe(source, rest)
        elsif parent.starts_with?("#{destination}/")
          targets << Target::Blocked
        end
      end
      return Target::Supplied if targets.any?(&.supplied?)
      targets.any?(&.blocked?) ? Target::Blocked : Target::Free
    end

    # Looks for *path* below *base*; a file in place of a directory blocks it.
    private def self.probe(base : String, path : String) : Target
      current = base
      path.split('/').each do |part|
        return Target::Free unless File.exists?(current)
        return Target::Blocked unless File.directory?(current)
        current = File.join(current, part)
      end
      File.exists?(current) ? Target::Supplied : Target::Free
    end

    private def self.normalize(path : String) : String
      Path.posix(path).normalize.to_s
    end
  end
end
