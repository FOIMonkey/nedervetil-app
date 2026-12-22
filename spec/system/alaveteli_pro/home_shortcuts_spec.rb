require 'spec_helper'
require 'integration/alaveteli_dsl'

RSpec.describe 'Home’s shortcuts as a tap target', js: true do
  let(:user) { FactoryBot.create(:pro_user) }
  let(:drafts_path) do
    alaveteli_pro_info_requests_path(
      'alaveteli_pro_request_filter[filter]' => 'draft'
    )
  end

  let(:draft_count) { 3 }

  before do
    with_feature_enabled(:alaveteli_pro)
    FactoryBot.create(:info_request, user: user)
    draft_count.times { FactoryBot.create(:draft_info_request, user: user) }
  end

  def boxes
    page.evaluate_script(<<~JS)
      (() => {
        const box = (node) => {
          const r = node.getBoundingClientRect();
          return { top: r.top, bottom: r.bottom, left: r.left, right: r.right,
                   href: node.getAttribute('href') };
        };
        return {
          links: [...document.querySelectorAll('.dashboard-shortcuts a')].map(box),
          others: [...document.querySelectorAll(
            '.dashboard-band h1, .home-spots a')].map(box)
        };
      })()
    JS
  end

  def href_at(x, y)
    page.evaluate_script(<<~JS)
      (() => {
        const link = document.elementFromPoint(#{x}, #{y})?.closest('a');
        return link ? link.getAttribute('href') : null;
      })()
    JS
  end

  # Require at least 2px clearance between touch targets.
  def too_close?(one, two, clear: 2)
    one['left'] - clear < two['right'] && two['left'] < one['right'] + clear &&
      one['top'] - clear < two['bottom'] && two['top'] < one['bottom'] + clear
  end

  [[1280, 720], [390, 844], [320, 640]].each do |width, height|
    it "gives each a 44px target of its own at #{width}px wide" do
      using_pro_session(login(user)) do
        page.current_window.resize_to(width, height)
        visit alaveteli_pro_dashboard_path
        found = boxes
        links = found['links']
        expect(links.map { |box| box['href'] }).
          to eq([alaveteli_pro_info_requests_path, drafts_path])

        links.each do |box|
          expect(box['bottom'] - box['top']).to be >= 44
          expect(box['right'] - box['left']).to be >= 44
          middle = (box['left'] + box['right']) / 2
          # Verify hit area extends to top and bottom padding edges.
          expect(href_at(middle, box['top'] + 2)).to eq(box['href'])
          expect(href_at(middle, box['bottom'] - 2)).to eq(box['href'])
          found['others'].each do |other|
            near = other['href'] || 'the heading'
            expect(too_close?(box, other)).to be(false),
              "#{box['href']} is within 2px of #{near}"
          end
        end
        expect(too_close?(*links)).to be(false)

        # Gap between adjacent links hits neither target.
        first, second = links
        if first['top'] == second['top']
          gap = (first['right'] + second['left']) / 2
          expect(href_at(gap, (first['top'] + first['bottom']) / 2)).to be_nil
        end

        links.each do |box|
          visit alaveteli_pro_dashboard_path
          page.driver.browser.mouse.click(
            x: (box['left'] + box['right']) / 2, y: box['top'] + 3
          )
          expect(page).to have_current_path(box['href'])
        end
      end
    end
  end

  # Use touch events (not mouse clicks) to verify heading taps do not snap onto
  # wrapped links.
  describe 'by touch' do
    def cdp(method, **params)
      page.driver.browser.page.command(method, **params)
    end

    def phone(width, height, text_size)
      cdp('Emulation.setDeviceMetricsOverride',
          width: width, height: height, deviceScaleFactor: 1, mobile: true)
      cdp('Emulation.setTouchEmulationEnabled',
          enabled: true, maxTouchPoints: 5)
      cdp('Page.setFontSizes', fontSizes: { standard: text_size, fixed: 13 })
    end

    def tap_at(x, y)
      point = { x: x, y: y, radiusX: 1, radiusY: 1, force: 1 }
      cdp('Input.dispatchTouchEvent', type: 'touchStart', touchPoints: [point])
      cdp('Input.dispatchTouchEvent', type: 'touchEnd', touchPoints: [])
    end

    # Intercept click to record which href a touch tap activates.
    def link_tapped_at(x, y)
      page.execute_script(<<~JS)
        window.tapped = undefined;
        window.addEventListener('click', (event) => {
          window.tapped = event.target.closest('a')?.getAttribute('href') || 'none';
          event.preventDefault();
        }, { capture: true, once: true });
      JS
      tap_at(x, y)
      Timeout.timeout(Capybara.default_max_wait_time) do
        sleep 0.05 until page.evaluate_script('window.tapped')
      end
      page.evaluate_script('window.tapped')
    end

    # Scroll heading into view when large text pushes shortcuts below the fold.
    def home
      visit alaveteli_pro_dashboard_path
      page.execute_script(
        "document.querySelector('.dashboard-band h1').scrollIntoView()"
      )
    end

    after do
      cdp('Emulation.clearDeviceMetricsOverride')
      cdp('Emulation.setTouchEmulationEnabled', enabled: false)
      cdp('Page.setFontSizes', fontSizes: { standard: 16, fixed: 13 })
    end

    [[320, 640, 3, 16], [375, 812, 3, 16], [384, 812, 1, 16],
     [384, 812, 3, 16], [390, 844, 3, 16], [390, 844, 3, 32],
     [320, 640, 1, 32]].each do |width, height, count, text_size|
      context "at #{width}px with #{count} draft(s) and #{text_size}px text" do
        let(:draft_count) { count }

        it 'opens only the shortcut tapped, never one tapped near on the heading' do
          using_pro_session(login(user)) do
            phone(width, height, text_size)
            home
            found = boxes
            heading = found['others'].first
            links = found['links']
            expect(links.map { |box| box['href'] }).
              to eq([alaveteli_pro_info_requests_path, drafts_path])

            [heading['left'] + 4, (heading['left'] + heading['right']) / 2,
             heading['right'] - 4].product([1, 3, 6]).each do |x, inside|
              expect(link_tapped_at(x, heading['bottom'] - inside)).
                to eq('none'), "a tap #{inside}px inside the heading's " \
                               "bottom at x=#{x.round} opened a link"
            end

            links.product(%i[top bottom]).each do |box, edge|
              home
              y = edge == :top ? box['top'] + 2 : box['bottom'] - 2
              tap_at((box['left'] + box['right']) / 2, y)
              expect(page).to have_current_path(box['href'])
            end
          end
        end
      end
    end
  end
end
