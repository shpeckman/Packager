module Packager
  # :nodoc:
  module Publication
    # Renames each staged file to its destination, or restores all destinations.
    def self.publish(moves : Array(Tuple(String, String)), workspace : String) : Nil
      backups = [] of Tuple(String, String)
      published = [] of String
      begin
        moves.each do |_, path|
          next unless File.exists?(path) || File.symlink?(path)
          backup = File.join(workspace, "backups", File.basename(path))
          Dir.mkdir_p(File.dirname(backup))
          File.rename(path, backup)
          backups << {backup, path}
        end
        moves.each do |staged_path, path|
          File.rename(staged_path, path)
          published << path
        end
      rescue ex : Exception
        published.reverse_each do |path|
          File.delete(path) if File.exists?(path) || File.symlink?(path)
        end
        backups.reverse_each { |backup, destination| File.rename(backup, destination) }
        raise ex
      end
    end
  end
end
