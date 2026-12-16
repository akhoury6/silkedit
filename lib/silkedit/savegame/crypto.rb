module Silkedit::Savegame
  # AES-256 in ECB mode with PKCS#7 padding, which is how the games encrypt their save files. Written in plain Ruby
  # so that silkedit does not depend on a system OpenSSL library. Only what the save files need is implemented: one
  # fixed 256-bit key, whole-buffer encrypt and decrypt.
  module Crypto
    AES_KEY = YAML.safe_load_file(File.join(Silkedit::LIBDIR, 'config', 'savegame.yaml'), symbolize_names: true)[:aes_key]
    BLOCK_SIZE = 16
    ROUNDS = 14

    def initialize(key)
      @aes_key = key
    end

    # --- Lookup tables -------------------------------------------------------------------------------------------

    # The AES S-box, generated rather than typed out: each entry is the multiplicative inverse in GF(2^8) put
    # through the standard affine transform.
    SBOX = begin
      box = Array.new(256)
      rotl8 = ->(x, n) { ((x << n) | (x >> (8 - n))) & 0xff }
      p = q = 1
      loop do
        p = (p ^ (p << 1) ^ (p & 0x80 == 0 ? 0 : 0x1b)) & 0xff # p * 3
        q = (q ^ (q << 1)) & 0xff                              # q / 3
        q = (q ^ (q << 2)) & 0xff
        q = (q ^ (q << 4)) & 0xff
        q ^= 0x09 unless q & 0x80 == 0
        box[p] = q ^ rotl8.(q, 1) ^ rotl8.(q, 2) ^ rotl8.(q, 3) ^ rotl8.(q, 4) ^ 0x63
        break if p == 1
      end
      box[0] = 0x63
      box.freeze
    end
    INV_SBOX = SBOX.each_with_index.with_object(Array.new(256)) { |(v, i), inv| inv[v] = i }.freeze

    # Multiplication in GF(2^8)
    def self.gmul(a, b)
      r = 0
      8.times do
        r ^= a unless b & 1 == 0
        a = (a << 1) ^ (a & 0x80 == 0 ? 0 : 0x11b)
        b >>= 1
      end
      r & 0xff
    end

    def self.rotr32(w, n)
      ((w >> n) | (w << (32 - n))) & 0xffffffff
    end

    # Round tables: each combines the byte substitution with the column mixing for one byte position, so a round
    # is four lookups per column.
    TE0 = SBOX.map { |s| (gmul(s, 2) << 24) | (s << 16) | (s << 8) | gmul(s, 3) }.freeze
    TE1 = TE0.map { |w| rotr32(w, 8) }.freeze
    TE2 = TE0.map { |w| rotr32(w, 16) }.freeze
    TE3 = TE0.map { |w| rotr32(w, 24) }.freeze
    TD0 = INV_SBOX.map { |s| (gmul(s, 14) << 24) | (gmul(s, 9) << 16) | (gmul(s, 13) << 8) | gmul(s, 11) }.freeze
    TD1 = TD0.map { |w| rotr32(w, 8) }.freeze
    TD2 = TD0.map { |w| rotr32(w, 16) }.freeze
    TD3 = TD0.map { |w| rotr32(w, 24) }.freeze

    # --- Key schedule --------------------------------------------------------------------------------------------

    def self.sub_word(w)
      (SBOX[w >> 24] << 24) | (SBOX[(w >> 16) & 0xff] << 16) | (SBOX[(w >> 8) & 0xff] << 8) | SBOX[w & 0xff]
    end

    # Expands the 256-bit key into the 60 round-key words used for encryption.
    def self.expand_key(key)
      key = key.b
      raise ArgumentError, "AES-256 needs a 32 byte key, got #{key.bytesize}" unless key.bytesize == 32
      w = key.unpack('N8')
      rcon = 1
      (8...(4 * (ROUNDS + 1))).each do |i|
        t = w[i - 1]
        if (i % 8).zero?
          t = sub_word(((t << 8) | (t >> 24)) & 0xffffffff) ^ (rcon << 24)
          rcon = gmul(rcon, 2)
        elsif i % 8 == 4
          t = sub_word(t)
        end
        w << (w[i - 8] ^ t)
      end
      w.freeze
    end

    # Round keys for decryption: the encryption keys in reverse round order, with the column mixing undone on all
    # but the first and last so decryption can use the same four-lookup round shape.
    def self.invert_key(enc)
      dec = []
      ROUNDS.downto(0) { |r| dec.concat(enc[4 * r, 4]) }
      (4...(4 * ROUNDS)).each do |i|
        w = dec[i]
        dec[i] = TD0[SBOX[w >> 24]] ^ TD1[SBOX[(w >> 16) & 0xff]] ^ TD2[SBOX[(w >> 8) & 0xff]] ^ TD3[SBOX[w & 0xff]]
      end
      dec.freeze
    end

    ENC_KEY = expand_key(AES_KEY)
    DEC_KEY = invert_key(ENC_KEY)

    # --- Public interface ----------------------------------------------------------------------------------------

    # Encrypts a string, padding it to a whole number of blocks. Returns a binary string.
    def self.aes_encrypt(data)
      data = data.b
      pad = BLOCK_SIZE - (data.bytesize % BLOCK_SIZE)
      words = (data + (pad.chr * pad)).unpack('N*')
      rk = ENC_KEY
      out = []
      i = 0
      while i < words.length
        s0 = words[i] ^ rk[0]
        s1 = words[i + 1] ^ rk[1]
        s2 = words[i + 2] ^ rk[2]
        s3 = words[i + 3] ^ rk[3]
        k = 4
        (ROUNDS - 1).times do
          t0 = TE0[s0 >> 24] ^ TE1[(s1 >> 16) & 0xff] ^ TE2[(s2 >> 8) & 0xff] ^ TE3[s3 & 0xff] ^ rk[k]
          t1 = TE0[s1 >> 24] ^ TE1[(s2 >> 16) & 0xff] ^ TE2[(s3 >> 8) & 0xff] ^ TE3[s0 & 0xff] ^ rk[k + 1]
          t2 = TE0[s2 >> 24] ^ TE1[(s3 >> 16) & 0xff] ^ TE2[(s0 >> 8) & 0xff] ^ TE3[s1 & 0xff] ^ rk[k + 2]
          t3 = TE0[s3 >> 24] ^ TE1[(s0 >> 16) & 0xff] ^ TE2[(s1 >> 8) & 0xff] ^ TE3[s2 & 0xff] ^ rk[k + 3]
          s0 = t0
          s1 = t1
          s2 = t2
          s3 = t3
          k += 4
        end
        out << (((SBOX[s0 >> 24] << 24) | (SBOX[(s1 >> 16) & 0xff] << 16) | (SBOX[(s2 >> 8) & 0xff] << 8) | SBOX[s3 & 0xff]) ^ rk[k])
        out << (((SBOX[s1 >> 24] << 24) | (SBOX[(s2 >> 16) & 0xff] << 16) | (SBOX[(s3 >> 8) & 0xff] << 8) | SBOX[s0 & 0xff]) ^ rk[k + 1])
        out << (((SBOX[s2 >> 24] << 24) | (SBOX[(s3 >> 16) & 0xff] << 16) | (SBOX[(s0 >> 8) & 0xff] << 8) | SBOX[s1 & 0xff]) ^ rk[k + 2])
        out << (((SBOX[s3 >> 24] << 24) | (SBOX[(s0 >> 16) & 0xff] << 16) | (SBOX[(s1 >> 8) & 0xff] << 8) | SBOX[s2 & 0xff]) ^ rk[k + 3])
        i += 4
      end
      out.pack('N*')
    end

    # Decrypts a string produced by aes_encrypt (or by the game) and removes the padding. Returns a binary string.
    # Raises ArgumentError when the data is not a whole number of blocks or the padding is not valid, which is
    # what a wrong key or a corrupt file looks like.
    def self.aes_decrypt(data)
      data = data.b
      if data.empty? || data.bytesize % BLOCK_SIZE != 0
        raise ArgumentError, "Encrypted data must be a non-empty multiple of #{BLOCK_SIZE} bytes, got #{data.bytesize}"
      end
      words = data.unpack('N*')
      rk = DEC_KEY
      out = []
      i = 0
      while i < words.length
        s0 = words[i] ^ rk[0]
        s1 = words[i + 1] ^ rk[1]
        s2 = words[i + 2] ^ rk[2]
        s3 = words[i + 3] ^ rk[3]
        k = 4
        (ROUNDS - 1).times do
          t0 = TD0[s0 >> 24] ^ TD1[(s3 >> 16) & 0xff] ^ TD2[(s2 >> 8) & 0xff] ^ TD3[s1 & 0xff] ^ rk[k]
          t1 = TD0[s1 >> 24] ^ TD1[(s0 >> 16) & 0xff] ^ TD2[(s3 >> 8) & 0xff] ^ TD3[s2 & 0xff] ^ rk[k + 1]
          t2 = TD0[s2 >> 24] ^ TD1[(s1 >> 16) & 0xff] ^ TD2[(s0 >> 8) & 0xff] ^ TD3[s3 & 0xff] ^ rk[k + 2]
          t3 = TD0[s3 >> 24] ^ TD1[(s2 >> 16) & 0xff] ^ TD2[(s1 >> 8) & 0xff] ^ TD3[s0 & 0xff] ^ rk[k + 3]
          s0 = t0
          s1 = t1
          s2 = t2
          s3 = t3
          k += 4
        end
        out << (((INV_SBOX[s0 >> 24] << 24) | (INV_SBOX[(s3 >> 16) & 0xff] << 16) | (INV_SBOX[(s2 >> 8) & 0xff] << 8) | INV_SBOX[s1 & 0xff]) ^ rk[k])
        out << (((INV_SBOX[s1 >> 24] << 24) | (INV_SBOX[(s0 >> 16) & 0xff] << 16) | (INV_SBOX[(s3 >> 8) & 0xff] << 8) | INV_SBOX[s2 & 0xff]) ^ rk[k + 1])
        out << (((INV_SBOX[s2 >> 24] << 24) | (INV_SBOX[(s1 >> 16) & 0xff] << 16) | (INV_SBOX[(s0 >> 8) & 0xff] << 8) | INV_SBOX[s3 & 0xff]) ^ rk[k + 2])
        out << (((INV_SBOX[s3 >> 24] << 24) | (INV_SBOX[(s2 >> 16) & 0xff] << 16) | (INV_SBOX[(s1 >> 8) & 0xff] << 8) | INV_SBOX[s0 & 0xff]) ^ rk[k + 3])
        i += 4
      end
      plain = out.pack('N*')
      pad = plain.getbyte(-1)
      unless pad.between?(1, BLOCK_SIZE) && plain.byteslice(-pad, pad) == (pad.chr * pad).b
        raise ArgumentError, 'Decryption failed: bad padding (wrong key or corrupt data)'
      end
      plain.byteslice(0, plain.bytesize - pad)
    end
  end
end
