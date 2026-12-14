# Pin npm packages by running ./bin/importmap

pin "@hotwired/stimulus", to: "stimulus.min.js"
pin "@hotwired/stimulus-loading", to: "stimulus-loading.js"
pin "@hotwired/turbo-rails", to: "turbo.min.js"
# Pinned here for `bin/importmap audit`; only an admin controller imports it,
# so public pages are not told to fetch it.
pin "sortablejs", preload: false # @1.15.2

pin "public", to: "public/index.js"
pin_all_from "app/javascript/controllers", under: "controllers"
pin_all_from "app/javascript/helpers", under: "helpers"
# The box and text editors' modules, fetched only by their controllers.
pin_all_from "app/javascript/editor", under: "editor", preload: false
pin_all_from "app/javascript/public/controllers",
             under: "controllers", to: "public/controllers"
pin_all_from "app/javascript/public/helpers",
             under: "helpers", to: "public/helpers"
