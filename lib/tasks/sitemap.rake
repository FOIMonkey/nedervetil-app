namespace :sitemap do
  desc 'Write the files that /sitemap.xml and its numbered files serve'
  task generate: :environment do
    PublicSitemap.write!
  end
end
