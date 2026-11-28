require "zlib"

module InstantRecord
  module Native
    # What changed between two files, as what to copy from the old one and what
    # to put between. An app applies it (ReleasePatch.swift), and takes the
    # result only if it has the digest the signed list gives.
    #
    # "IRP1", the length of the new file in eight bytes, and then raw DEFLATE of
    # steps until that length: how many new bytes, those bytes, how many to copy,
    # and, if any, how far from where the last copy ended (zigzag). Numbers are
    # LEB128, low part first.
    module ReleasePatch
      MAGIC = "IRP1".b
      BLOCK = 16
      # A block seen this often (zeros, say) is not looked up at every place.
      STEP = 8

      class Invalid < ArgumentError; end

      class << self
        def make(old, new)
          old = old.b
          new = new.b
          MAGIC + [new.bytesize].pack("Q<") + deflate(steps(old, new))
        end

        # As the app does. Ruby needs it only to test what it made.
        def apply(old, patch)
          raise Invalid, "not a patch" unless patch.byteslice(0, 4) == MAGIC && patch.bytesize >= 12

          old = old.b
          size = patch.byteslice(4, 8).unpack1("Q<")
          steps = Zlib::Inflate.new(-Zlib::MAX_WBITS).inflate(patch.byteslice(12..))
          at = from = 0
          out = "".b
          while out.bytesize < size
            length, at = number(steps, at)
            raise Invalid, "bytes past the end" if at + length > steps.bytesize || out.bytesize + length > size
            out << steps.byteslice(at, length)
            at += length
            copied, at = number(steps, at)
            next if copied.zero?

            away, at = number(steps, at)
            from += away.even? ? away / 2 : -(away + 1) / 2
            raise Invalid, "a copy past the end" if from.negative? || from + copied > old.bytesize || out.bytesize + copied > size
            out << old.byteslice(from, copied)
            from += copied
          end
          raise Invalid, "more than the file" unless at == steps.bytesize

          out
        rescue Zlib::Error
          raise Invalid, "not a patch"
        end

        private

        def deflate(text)
          deflater = Zlib::Deflate.new(Zlib::BEST_COMPRESSION, -Zlib::MAX_WBITS)
          deflater.deflate(text, Zlib::FINISH)
        ensure
          deflater&.close
        end

        def steps(old, new)
          index = {}
          (0..(old.bytesize - BLOCK)).step(STEP) { |at| index[old.byteslice(at, BLOCK)] ||= at }
          out = "".b
          from = last = at = 0
          limit = new.bytesize - BLOCK
          while at <= limit
            # Going on where the last copy ended is looked at first.
            found = index[new.byteslice(at, BLOCK)]
            follow = from + (at - last)
            found = follow if new.byteslice(at, BLOCK) == old.byteslice(follow, BLOCK)
            unless found
              at += 1
              next
            end

            start = at
            while start > last && found.positive? && new.getbyte(start - 1) == old.getbyte(found - 1)
              start -= 1
              found -= 1
            end
            length = common(old, found, new, start)
            literal(out, new, last, start)
            put(out, length)
            away = found - from
            put(out, away.negative? ? -away * 2 - 1 : away * 2)
            from = found + length
            last = at = start + length
          end
          if last < new.bytesize
            literal(out, new, last, new.bytesize)
            put(out, 0)
          end
          out
        end

        # Ever larger pieces are compared, and the last one by the byte.
        def common(old, from, new, at)
          length = 0
          piece = BLOCK
          most = [old.bytesize - from, new.bytesize - at].min
          while length + piece <= most && old.byteslice(from + length, piece) == new.byteslice(at + length, piece)
            length += piece
            piece *= 2 if piece < 65_536
          end
          while piece > 1
            piece /= 2
            length += piece if length + piece <= most && old.byteslice(from + length, piece) == new.byteslice(at + length, piece)
          end
          length += 1 while length < most && old.getbyte(from + length) == new.getbyte(at + length)
          length
        end

        def literal(out, new, from, to)
          put(out, to - from)
          out << new.byteslice(from, to - from)
        end

        def put(out, number)
          while number > 127
            out << (number & 127 | 128)
            number >>= 7
          end
          out << number
        end

        def number(text, at)
          value = shift = 0
          loop do
            byte = text.getbyte(at) or raise Invalid, "cut short"
            raise Invalid, "a number too large" if shift > 56
            at += 1
            value |= (byte & 127) << shift
            return [value, at] if byte < 128

            shift += 7
          end
        end
      end
    end
  end
end
