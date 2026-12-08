# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "fileutils"
require_relative "../../../rake/address_components/release_plan"

class AddressComponentsReleasePlanTest < Minitest::Test
  ReleasePlan = Worldwide::AddressComponents::ReleasePlan

  class << self
    # Files the exporter writes, generated once for the verify tests.
    def exported_dir
      @exported_dir ||= Dir.mktmpdir("address-components").tap do |dir|
        Minitest.after_run { FileUtils.remove_entry(dir) }
        Worldwide::AddressComponents.write(dir, release: "2026-12-08", commit: "abc1234")
      end
    end
  end

  def test_find_previous_returns_the_publication_date_and_the_latest_earlier_release_with_files
    releases = [
      release_entry("v4.1.0", "2026-12-08T15:00:00Z"),
      release_entry("v4.0.1", "2026-12-03T10:00:00Z", assets: artifact_assets),
      release_entry("v4.0.0", "2026-12-02T10:00:00Z", assets: artifact_assets),
    ]

    assert_equal({ date: "2026-12-08", previous_tag: "v4.0.1" }, ReleasePlan.find_previous(releases, tag: "v4.1.0"))
  end

  def test_find_previous_skips_drafts_prereleases_and_releases_without_files
    releases = [
      release_entry("v4.1.0", "2026-12-08T15:00:00Z"),
      release_entry("v4.1.0.rc1", "2026-12-07T10:00:00Z", assets: artifact_assets, prerelease: true),
      release_entry("v4.0.2", nil, assets: artifact_assets, draft: true),
      release_entry("v4.0.1", "2026-12-04T10:00:00Z", assets: ["notes.txt"]),
      release_entry("v4.0.0", "2026-12-02T10:00:00Z", assets: artifact_assets),
    ]

    assert_equal("v4.0.0", ReleasePlan.find_previous(releases, tag: "v4.1.0")[:previous_tag])
  end

  def test_find_previous_ignores_releases_published_after_the_tag
    releases = [
      release_entry("v4.1.1", "2026-12-10T10:00:00Z", assets: artifact_assets),
      release_entry("v4.1.0", "2026-12-08T15:00:00Z"),
      release_entry("v4.0.0", "2026-12-02T10:00:00Z", assets: artifact_assets),
    ]

    assert_equal("v4.0.0", ReleasePlan.find_previous(releases, tag: "v4.1.0")[:previous_tag])
  end

  def test_find_previous_finds_no_release_before_the_first_one_with_files
    releases = [release_entry("v4.1.0", "2026-12-08T15:00:00Z"), release_entry("v4.0.0", "2026-12-02T10:00:00Z")]

    assert_nil(ReleasePlan.find_previous(releases, tag: "v4.1.0")[:previous_tag])
  end

  def test_find_previous_uses_the_utc_publication_date
    releases = [release_entry("v4.1.0", "2026-12-08T20:30:00-05:00")]

    assert_equal("2026-12-09", ReleasePlan.find_previous(releases, tag: "v4.1.0")[:date])
  end

  def test_find_previous_without_a_tag_previews_the_next_release
    releases = [
      release_entry("v4.1.0", "2026-12-08T15:00:00Z", assets: artifact_assets),
      release_entry("v4.0.0", "2026-12-02T10:00:00Z", assets: artifact_assets),
    ]
    now = Time.utc(2026, 12, 9, 1, 0)

    assert_equal({ date: "2026-12-09", previous_tag: "v4.1.0" }, ReleasePlan.find_previous(releases, tag: nil, now: now))
  end

  def test_find_previous_rejects_a_tag_without_a_published_release
    releases = [release_entry("v4.1.0", nil, draft: true)]

    assert_raises(ReleasePlan::Error) { ReleasePlan.find_previous(releases, tag: "v4.0.0") }
    assert_raises(ReleasePlan::Error) { ReleasePlan.find_previous(releases, tag: "v4.1.0") }
  end

  def test_content_hash_ignores_the_release_and_the_order_of_keys
    reordered = artifact(release: "2027-01-01").to_a.reverse.to_h

    assert_equal(ReleasePlan.content_hash(artifact), ReleasePlan.content_hash(reordered))
  end

  def test_content_hash_covers_the_schema_version
    refute_equal(ReleasePlan.content_hash(artifact), ReleasePlan.content_hash(artifact(schema_version: "1.1.0")))
  end

  def test_first_release_uses_the_publication_date
    plan = ReleasePlan.new(candidate: artifact, date: "2026-12-08")

    assert_predicate(plan, :first?)
    assert_predicate(plan, :changed?)
    assert_equal("2026-12-08", plan.release)
    assert_includes(plan.notes, "These are the first published files: 3 countries, 1 of them with a structured layout.")
  end

  def test_unchanged_content_keeps_the_previous_release
    plan = plan_against(artifact(release: "2026-12-01"), candidate: artifact, date: "2026-12-08")

    refute_predicate(plan, :changed?)
    assert_equal("2026-12-01", plan.release)
    assert_includes(plan.notes, "The content is the same as in v4.0.0, so the release stays `2026-12-01`.")
  end

  def test_a_schema_version_change_alone_is_a_new_release
    plan = plan_against(artifact(release: "2026-12-01"), candidate: artifact(schema_version: "1.1.0"), date: "2026-12-08")

    assert_predicate(plan, :changed?)
    assert_equal("2026-12-08", plan.release)
    assert_equal(["1.0.0", "1.1.0"], plan.schema_change)
    refute_predicate(plan, :major_schema_change?)
    assert_empty(plan.changed_countries)
    assert_includes(plan.notes, "- Schema `1.0.0` to `1.1.0`.\n")
  end

  def test_a_second_change_on_the_same_day_gets_a_sequence_number
    assert_equal("2026-12-08.1", plan_against(artifact(release: "2026-12-08"), candidate: changed_artifact, date: "2026-12-08").release)
    assert_equal("2026-12-08.2", plan_against(artifact(release: "2026-12-08.1"), candidate: changed_artifact, date: "2026-12-08").release)
  end

  def test_a_change_on_a_later_day_drops_the_sequence_number
    plan = plan_against(artifact(release: "2026-12-08.3"), candidate: changed_artifact, date: "2026-12-09")

    assert_equal("2026-12-09", plan.release)
  end

  def test_a_major_schema_version_change_is_called_out
    plan = plan_against(artifact(schema_version: "1.4.0"), candidate: artifact(schema_version: "2.0.0"), date: "2026-12-08")

    assert_predicate(plan, :major_schema_change?)
    assert_includes(plan.notes, "- Schema `1.4.0` to `2.0.0`. This is a major version change")
  end

  def test_rejects_a_date_before_the_previous_release
    plan = plan_against(artifact(release: "2026-12-08"), candidate: changed_artifact, date: "2026-12-07")

    assert_raises(ReleasePlan::Error) { plan.release }
  end

  def test_rejects_a_previous_release_id_that_is_not_a_date
    plan = plan_against(artifact(release: "v4.0.0"), candidate: changed_artifact, date: "2026-12-08")

    assert_raises(ReleasePlan::Error) { plan.release }
  end

  def test_rejects_a_date_that_is_not_yyyy_mm_dd
    assert_raises(ArgumentError) { ReleasePlan.new(candidate: artifact, date: "2026-12-08.1") }
  end

  def test_lists_the_countries_whose_data_changed_and_those_added_or_removed
    previous = artifact(countries: [country("BR", coverage: "structured"), country("CA"), country("JP")])
    candidate = artifact(countries: [country("BR", coverage: "structured", city_label: "Município"), country("CA"), country("XK")])
    plan = plan_against(previous, candidate: candidate, date: "2026-12-08")

    assert_equal(["BR"], plan.changed_countries)
    assert_equal(["XK"], plan.added_countries)
    assert_equal(["JP"], plan.removed_countries)
    assert_includes(plan.notes, "- Countries whose data changed: BR.\n- Countries added: XK.\n- Countries removed: JP.\n")
  end

  def test_a_country_that_loses_its_structured_layout_is_called_out_as_breaking_for_forms
    previous = artifact(countries: [country("PE", coverage: "structured")])
    candidate = artifact(countries: [country("PE")])
    plan = plan_against(previous, candidate: candidate, date: "2026-12-08")

    assert_equal([["PE", "structured", "flat"]], plan.coverage_changes)
    assert_includes(plan.notes, "- PE changed from `structured` to `flat` coverage. Forms that use its structured layouts must use its flat layouts.")
  end

  def test_lists_other_top_level_properties_that_changed
    plan = plan_against(artifact, candidate: artifact.merge("locale" => "fr"), date: "2026-12-08")

    assert_equal(["locale"], plan.other_changes)
    assert_includes(plan.notes, "- Other properties changed: `locale`.")
  end

  def test_notes_start_with_the_marker_the_workflow_looks_for
    assert(ReleasePlan.new(candidate: artifact, date: "2026-12-08").notes.start_with?("#{ReleasePlan::NOTES_MARKER}\n"))
  end

  def test_outputs
    plan = plan_against(artifact(release: "2026-12-01"), candidate: artifact, date: "2026-12-08")

    assert_equal({ release: "2026-12-01", changed: false, content_hash: ReleasePlan.content_hash(artifact) }, plan.outputs)
  end

  def test_verify_accepts_the_files_the_exporter_writes
    with_exported_files do |dir, artifact|
      ReleasePlan.verify(dir, release: "2026-12-08", planned_content_hash: ReleasePlan.content_hash(artifact))
    end
  end

  def test_verify_rejects_a_different_release_id
    with_exported_files do |dir, artifact|
      error = assert_raises(ReleasePlan::Error) do
        ReleasePlan.verify(dir, release: "2026-12-08.1", planned_content_hash: ReleasePlan.content_hash(artifact))
      end

      assert_match("address-components.json has release 2026-12-08, not 2026-12-08.1", error.message)
      assert_match("manifest.json has release 2026-12-08, not 2026-12-08.1", error.message)
    end
  end

  def test_verify_rejects_content_other_than_the_planned_content
    with_exported_files do |dir, _artifact|
      error = assert_raises(ReleasePlan::Error) { ReleasePlan.verify(dir, release: "2026-12-08", planned_content_hash: "0" * 64) }

      assert_match("different content from the one the plan was made for", error.message)
    end
  end

  def test_verify_rejects_an_artifact_that_does_not_match_the_manifest_or_the_schema
    with_exported_files do |dir, artifact|
      artifact["countries"].first["coverage"] = "partial"
      File.write(File.join(dir, "address-components.json"), JSON.pretty_generate(artifact) + "\n")

      error = assert_raises(ReleasePlan::Error) do
        ReleasePlan.verify(dir, release: "2026-12-08", planned_content_hash: ReleasePlan.content_hash(artifact))
      end

      assert_match("manifest.json has a sha256 that doesn't match address-components.json", error.message)
      assert_match("address-components.json doesn't match the schema", error.message)
    end
  end

  private

  def artifact(release: "2026-12-01", schema_version: "1.0.0", countries: nil)
    countries ||= [country("BR", coverage: "structured"), country("CA"), country("JP")]
    { "schemaVersion" => schema_version, "release" => release, "locale" => "en", "countries" => countries }
  end

  def changed_artifact
    artifact(countries: [country("BR", coverage: "structured", city_label: "Município"), country("CA"), country("JP")])
  end

  def country(code, coverage: "flat", city_label: "City")
    {
      "code" => code,
      "name" => code,
      "coverage" => coverage,
      "fields" => [{ "key" => "city", "label" => city_label, "kind" => "standard", "requirement" => "required" }],
    }
  end

  def plan_against(previous, candidate:, date:)
    ReleasePlan.new(candidate: candidate, previous: previous, previous_tag: "v4.0.0", date: date)
  end

  def release_entry(tag, published_at, assets: [], draft: false, prerelease: false)
    { "tag_name" => tag, "draft" => draft, "prerelease" => prerelease, "published_at" => published_at, "assets" => assets }
  end

  def artifact_assets
    ["address-components.json", "manifest.json", "address-components.schema.json"]
  end

  def with_exported_files
    Dir.mktmpdir do |dir|
      FileUtils.cp_r(File.join(self.class.exported_dir, "."), dir)
      yield dir, ReleasePlan.read_json(File.join(dir, "address-components.json"))
    end
  end
end
