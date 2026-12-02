require 'office_package'
# The standalone gem also supports Ruby 3.4, where Pathname needs loading.
require 'pathname' # rubocop:disable Lint/RedundantRequireStatement
require 'zip'
require_relative '../../../spec/support/attachment_fixtures'
require_relative '../../../spec/support/office_fixtures'
