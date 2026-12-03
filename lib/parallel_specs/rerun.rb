module ParallelSpecs
  # How bin/parallel_specs reads rspec's JSON results when it runs a failed
  # file once more, alone. Examples are the hashes in the JSON's "examples".
  module Rerun
    # The spec file an example came from. Its "file_path" will not do: for
    # an example written in shared examples it names the file the shared
    # examples are in, which on its own runs nothing. The id names the spec
    # file that included them.
    def self.spec_file(example)
      example.fetch('id').sub(/\[[\d:]+\]\z/, '').delete_prefix('./')
    end

    def self.files(failed)
      failed.map { |example| spec_file(example) }.uniq
    end

    # Sorts the examples that failed in the first run, given the examples of
    # the run alone (nil when that run could not be read). Returns the
    # examples that still fail and those that are unsteady.
    #
    # Unsteady means the run alone ran the example and it passed. One that
    # failed again, was pending, or did not run at all still fails, and so
    # does any example that failed only in the run alone.
    def self.sort(failed, rerun)
      return [failed, []] unless rerun

      statuses = rerun.to_h { |example| [example['id'], example['status']] }
      unsteady, not_passed = failed.partition do |example|
        statuses[example['id']] == 'passed'
      end
      again = rerun.select { |example| example['status'] == 'failed' }
      ids = again.map { |example| example['id'] }
      [again + not_passed.reject { |example| ids.include?(example['id']) },
       unsteady]
    end
  end
end
