# frozen_string_literal: true

require "json"
require "time"
require "digest/sha2"
require_relative "exporter"

module Worldwide
  module AddressComponents
    # Decides what the Address Components files attached to a GitHub release of this gem contain.
    # .github/workflows/address-components-release.yml runs it through the
    # address_components:release rake tasks.
    #
    # Every release carries the files, so that releases/latest/download/<file> always resolves.
    # The artifact's release id changes only when its content does. The content is the whole
    # artifact except release, so a change to schemaVersion alone is a change.
    class ReleasePlan
      DATE_FORMAT = /\A\d{4}-\d{2}-\d{2}\z/
      RELEASE_FORMAT = /\A(\d{4}-\d{2}-\d{2})(?:\.([1-9]\d*))?\z/
      NOTES_MARKER = "<!-- address-components -->"

      class Error < StandardError; end

      class << self
        # releases are hashes with tag_name, draft, prerelease, published_at and assets (a list of
        # asset names), as the GitHub releases API returns them. Returns the UTC date on which tag
        # was published, and the tag of the latest release published before it that carries the
        # artifact, or nil. Without a tag, for a preview of the next release, the date is now's.
        def find_previous(releases, tag:, now: Time.now)
          published_at = tag.to_s.empty? ? now : publication_time(releases, tag)
          previous = releases
            .reject { |r| r["draft"] || r["prerelease"] || r["published_at"].nil? || r["tag_name"] == tag }
            .select { |r| r["assets"].include?(ARTIFACT_FILE) && Time.iso8601(r["published_at"]) < published_at }
            .max_by { |r| Time.iso8601(r["published_at"]) }

          { date: published_at.utc.strftime("%Y-%m-%d"), previous_tag: previous&.fetch("tag_name") }
        end

        # The SHA-256 of the artifact without release, with object keys sorted, so that neither
        # the release id nor the order of keys changes it.
        def content_hash(artifact)
          Digest::SHA256.hexdigest(JSON.generate(canonical(artifact.except("release"))))
        end

        # Checks the files exported to dir before they are attached: the release id, the
        # manifest's digest, the content the plan was made for, and the schema.
        def verify(dir, release:, planned_content_hash:)
          require "json_schemer"

          artifact_json = File.read(File.join(dir, ARTIFACT_FILE), encoding: "UTF-8")
          artifact = JSON.parse(artifact_json)
          manifest = read_json(File.join(dir, MANIFEST_FILE))
          schema = JSONSchemer.schema(read_json(File.join(dir, SCHEMA_FILE)))

          errors = []
          errors << "#{ARTIFACT_FILE} has release #{artifact["release"]}, not #{release}" unless artifact["release"] == release
          errors << "#{MANIFEST_FILE} has release #{manifest["release"]}, not #{release}" unless manifest["release"] == release
          unless manifest["schemaVersion"] == artifact["schemaVersion"]
            errors << "#{MANIFEST_FILE} has schemaVersion #{manifest["schemaVersion"]}, not #{artifact["schemaVersion"]}"
          end
          unless manifest.dig("artifact", "sha256") == Digest::SHA256.hexdigest(artifact_json)
            errors << "#{MANIFEST_FILE} has a sha256 that doesn't match #{ARTIFACT_FILE}"
          end
          errors << "#{ARTIFACT_FILE} has different content from the one the plan was made for" unless content_hash(artifact) == planned_content_hash
          schema.validate(artifact).first(5).each { |e| errors << "#{ARTIFACT_FILE} doesn't match the schema: #{e["error"]}" }
          raise Error, errors.join("\n") unless errors.empty?
        end

        # JSON is UTF-8 whatever the process's locale.
        def read_json(path)
          JSON.parse(File.read(path, encoding: "UTF-8"))
        end

        private

        def publication_time(releases, tag)
          current = releases.find { |r| r["tag_name"] == tag }
          raise Error, "No release has the tag #{tag}" if current.nil?
          raise Error, "The release #{tag} is not published" if current["draft"] || current["published_at"].nil?

          Time.iso8601(current["published_at"])
        end

        def canonical(value)
          case value
          when Hash then value.keys.sort.to_h { |key| [key, canonical(value[key])] }
          when Array then value.map { |item| canonical(item) }
          else value
          end
        end
      end

      attr_reader :date, :previous_tag, :content_hash

      # candidate is the artifact exported for this release, parsed. previous is the artifact
      # attached to previous_tag, parsed, or nil when no earlier release carries one. date is the
      # UTC date on which this release was published.
      def initialize(candidate:, date:, previous: nil, previous_tag: nil)
        raise ArgumentError, "date must be YYYY-MM-DD, got #{date.inspect}" unless date.to_s.match?(DATE_FORMAT)
        raise ArgumentError, "previous and previous_tag go together" unless previous.nil? == previous_tag.nil?

        @candidate = candidate
        @previous = previous
        @date = date
        @previous_tag = previous_tag
        @content_hash = self.class.content_hash(candidate)
      end

      def first?
        @previous.nil?
      end

      def changed?
        first? || content_hash != self.class.content_hash(@previous)
      end

      def previous_release
        @previous&.fetch("release")
      end

      # The release id: the date, with .N for the Nth content change after the first on the same
      # day. Unchanged content keeps the previous release id.
      def release
        @release ||= if first?
          date
        elsif changed?
          next_release
        else
          previous_release
        end
      end

      def added_countries
        return [] if first?

        (candidate_countries.keys - previous_countries.keys).sort
      end

      def removed_countries
        (previous_countries.keys - candidate_countries.keys).sort
      end

      def changed_countries
        common_countries.reject { |code| candidate_countries[code] == previous_countries[code] }
      end

      # [code, from, to] for each country whose coverage changed.
      def coverage_changes
        common_countries.filter_map do |code|
          from = previous_countries[code]["coverage"]
          to = candidate_countries[code]["coverage"]
          [code, from, to] unless from == to
        end
      end

      # [from, to] when schemaVersion changed, or nil.
      def schema_change
        return if first?

        from = @previous["schemaVersion"]
        to = @candidate["schemaVersion"]
        [from, to] unless from == to
      end

      def major_schema_change?
        !schema_change.nil? && schema_change.map { |version| version.split(".").first }.uniq.size > 1
      end

      # Top-level properties other than countries, release and schemaVersion whose value changed.
      def other_changes
        return [] if first?

        keys = (@candidate.keys | @previous.keys) - ["countries", "release", "schemaVersion"]
        keys.reject { |key| @candidate[key] == @previous[key] }.sort
      end

      def outputs
        { release: release, changed: changed?, content_hash: content_hash }
      end

      # Markdown for the release notes and the job summary. Its first line is NOTES_MARKER, which
      # the workflow looks for before it adds the notes to a release a second time.
      def notes
        lines = [NOTES_MARKER, "## Address Components", ""]
        lines << "This release carries the Address Components files `#{ARTIFACT_FILE}`, `#{MANIFEST_FILE}` and " \
          "`#{SCHEMA_FILE}`, with release `#{release}` and schema `#{@candidate["schemaVersion"]}`."
        lines << ""
        if first?
          structured = @candidate["countries"].count { |country| country["coverage"] == "structured" }
          lines << "These are the first published files: #{@candidate["countries"].size} countries, #{structured} of them with a structured layout."
        elsif !changed?
          lines << "The content is the same as in #{previous_tag}, so the release stays `#{release}`."
        else
          lines << "Changes since #{previous_tag}, release `#{previous_release}`:"
          lines << ""
          lines.concat(change_lines)
        end
        lines.join("\n") + "\n"
      end

      private

      def next_release
        previous_date, previous_sequence = parse_release(previous_release)
        raise Error, "#{date} is before the previous release, #{previous_release}" if date < previous_date

        date == previous_date ? "#{date}.#{previous_sequence.to_i + 1}" : date
      end

      def parse_release(release)
        match = RELEASE_FORMAT.match(release.to_s)
        raise Error, "The previous release id is not YYYY-MM-DD or YYYY-MM-DD.N: #{release.inspect}" if match.nil?

        match.captures
      end

      def change_lines
        lines = []
        if schema_change
          line = "- Schema `#{schema_change[0]}` to `#{schema_change[1]}`."
          line += " This is a major version change: check that your parser supports it before you update." if major_schema_change?
          lines << line
        end
        lines << "- Countries whose data changed: #{changed_countries.join(", ")}." if changed_countries.any?
        lines << "- Countries added: #{added_countries.join(", ")}." if added_countries.any?
        lines << "- Countries removed: #{removed_countries.join(", ")}." if removed_countries.any?
        coverage_changes.each do |code, from, to|
          line = "- #{code} changed from `#{from}` to `#{to}` coverage."
          line += " Forms that use its structured layouts must use its flat layouts." if to == "flat"
          lines << line
        end
        lines << "- Other properties changed: #{other_changes.map { |key| "`#{key}`" }.join(", ")}." if other_changes.any?
        lines
      end

      def candidate_countries
        @candidate_countries ||= by_code(@candidate)
      end

      def previous_countries
        @previous_countries ||= first? ? {} : by_code(@previous)
      end

      def by_code(artifact)
        artifact.fetch("countries").to_h { |country| [country.fetch("code"), country] }
      end

      def common_countries
        (candidate_countries.keys & previous_countries.keys).sort
      end
    end
  end
end
