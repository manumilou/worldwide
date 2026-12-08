# frozen_string_literal: true

# The steps of .github/workflows/address-components-release.yml that make decisions. Each task
# prints its results as key=value lines, and also appends them to $GITHUB_OUTPUT when it is set.
namespace :address_components do
  namespace :release do
    write_outputs = lambda do |outputs|
      lines = outputs.map { |key, value| "#{key}=#{value}" }
      puts lines
      File.write(ENV["GITHUB_OUTPUT"], lines.join("\n") + "\n", mode: "a") if ENV["GITHUB_OUTPUT"]
    end

    desc <<~DESCRIPTION
      Prints the UTC date on which the release TAG was published, and the tag of the latest
      release published before it that carries the Address Components files. Without TAG, for a
      preview of the next release, prints today's date and the latest release with the files.

      RELEASES is a file with one release per line, as JSON with tag_name, draft, prerelease,
      published_at and assets, a list of asset names.

      eg.: gh api --paginate "repos/Shopify/worldwide/releases?per_page=100" \\
             --jq '.[] | {tag_name, draft, prerelease, published_at, assets: [.assets[].name]}' > releases.jsonl
           bundle exec rake address_components:release:find_previous RELEASES=releases.jsonl TAG=v4.1.0
    DESCRIPTION
    task :find_previous do
      require_relative "../address_components/release_plan"

      releases = File.readlines(ENV.fetch("RELEASES"), chomp: true, encoding: "UTF-8").reject(&:empty?).map { |line| JSON.parse(line) }
      found = Worldwide::AddressComponents::ReleasePlan.find_previous(releases, tag: ENV["TAG"])
      write_outputs.call(date: found[:date], previous_tag: found[:previous_tag])
    end

    desc <<~DESCRIPTION
      Decides the release id of the Address Components files for a release, and writes its notes.

      CANDIDATE is the artifact exported for this release. PREVIOUS is the artifact attached to the
      release PREVIOUS_TAG; leave both unset for the first release. DATE is the UTC date on which
      this release was published. NOTES is the file to write the release notes to.

      Prints release (the id to export with), changed (whether the content differs from the
      previous release's) and content_hash.
    DESCRIPTION
    task :plan do
      require_relative "../address_components/release_plan"

      previous_tag = ENV["PREVIOUS_TAG"].to_s
      previous = previous_tag.empty? ? nil : Worldwide::AddressComponents::ReleasePlan.read_json(ENV.fetch("PREVIOUS"))
      plan = Worldwide::AddressComponents::ReleasePlan.new(
        candidate: Worldwide::AddressComponents::ReleasePlan.read_json(ENV.fetch("CANDIDATE")),
        previous: previous,
        previous_tag: previous_tag.empty? ? nil : previous_tag,
        date: ENV.fetch("DATE"),
      )
      File.write(ENV.fetch("NOTES"), plan.notes)
      write_outputs.call(plan.outputs)
    end

    desc <<~DESCRIPTION
      Checks the Address Components files in DIR before they are attached to a release: their
      release id is RELEASE, the manifest's digest matches the artifact, the artifact's content
      hash is CONTENT_HASH, and the artifact validates against the schema in DIR.
    DESCRIPTION
    task :verify do
      require_relative "../address_components/release_plan"

      Worldwide::AddressComponents::ReleasePlan.verify(
        ENV.fetch("DIR"),
        release: ENV.fetch("RELEASE"),
        planned_content_hash: ENV.fetch("CONTENT_HASH"),
      )
      puts "The files in #{ENV.fetch("DIR")} are ready for release #{ENV.fetch("RELEASE")}."
    end
  end
end
