module Disclosures
  class Renderer
    # Builds a composite PNG preview strip from rendered page PNGs, resizing
    # one page at a time.
    class PreviewStrip
      PAGES = 16
      WIDTH = 84
      HEIGHT = 116
      SIZE = "#{WIDTH}x#{HEIGHT}".freeze

      def self.render(job, first, paths)
        output = job.scratch("preview-#{first}.png")
        args = paths.each_with_index.flat_map do |path, index|
          tile = ['(', "png:#{path}", '-scale', SIZE, '-gravity', 'NorthWest',
                  '-background', 'white', '-extent', SIZE, '+repage', ')']
          tile << '-append' if index.positive?
          tile
        end
        # Quantise preview strips to a 255-colour palette; full pages stay
        # full-colour.
        AttachmentManagement::Command.run(
          'magick', *MAGICK_LIMITS, *args, '+dither', '-colors', '255',
          '-depth', '8', '-strip', "png:#{output}",
          job: job, timeout: 60
        )
        bytes = AttachmentManagement.read_output(output, job: job,
                                                         max: 1.megabyte)
        expected = [WIDTH, HEIGHT * paths.size]
        unless bytes.start_with?(Kind::PNG_START) && bytes.size >= 24 &&
               bytes.byteslice(16, 8).unpack('NN') == expected
          raise AttachmentManagement::Command::Failed, 'invalid preview strip'
        end

        bytes
      end
    end
  end
end
