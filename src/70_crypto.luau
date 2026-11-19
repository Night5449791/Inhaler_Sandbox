-- Base64, bit32-backed bit library, and the crypt table.
-- Everything here is pure Luau so the fake executor works without native support.

local bit32lib = bit32
if type(bit32lib) ~= 'table' then
	error('Inhaler_Executor: bit32 is required for 70_crypto.luau')
end

local band, bor, bxor, bnot = bit32lib.band, bit32lib.bor, bit32lib.bxor, bit32lib.bnot
local lshift, rshift, arshift = bit32lib.lshift, bit32lib.rshift, bit32lib.arshift
local lrotate, rrotate, btest = bit32lib.lrotate, bit32lib.rrotate, bit32lib.btest
local extract, replacebits = bit32lib.extract, bit32lib.replace
local countlz, countrz = bit32lib.countlz, bit32lib.countrz

local function define(name, provider, kind)
	InhalerExecutor.define(name, provider, kind)
end

local Alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
local Lookup = {}

for index = 1, #Alphabet do
	Lookup[Alphabet:sub(index, index)] = index - 1
end

local function base64Encode(data)
	data = tostring(data)

	local out = {}
	local index = 1

	while index <= #data do
		local first = data:byte(index) or 0
		local second = data:byte(index + 1)
		local third = data:byte(index + 2)
		local value = first * 65536 + (second or 0) * 256 + (third or 0)

		local a = math.floor(value / 262144) % 64
		local b = math.floor(value / 4096) % 64
		local c = math.floor(value / 64) % 64
		local d = value % 64

		local chunk = Alphabet:sub(a + 1, a + 1)..Alphabet:sub(b + 1, b + 1)
		chunk = chunk..(second and Alphabet:sub(c + 1, c + 1) or '=')
		chunk = chunk..(third and Alphabet:sub(d + 1, d + 1) or '=')

		out[#out + 1] = chunk
		index = index + 3
	end

	return table.concat(out)
end

local function base64Decode(data)
	data = tostring(data):gsub('%s+', '')

	local out = {}
	local index = 1

	while index <= #data do
		local first = Lookup[data:sub(index, index)]
		if not first then
			break
		end

		local second = Lookup[data:sub(index + 1, index + 1)] or 0
		local third = Lookup[data:sub(index + 2, index + 2)]
		local fourth = Lookup[data:sub(index + 3, index + 3)]
		local value = first * 262144 + second * 4096 + (third or 0) * 64 + (fourth or 0)

		out[#out + 1] = string.char(math.floor(value / 65536) % 256)
		if third then
			out[#out + 1] = string.char(math.floor(value / 256) % 256)
		end
		if fourth then
			out[#out + 1] = string.char(value % 256)
		end

		index = index + 4
	end

	return table.concat(out)
end

local Base64Table = {
	encode = function(data)
		return base64Encode(data)
	end,
	decode = function(data)
		return base64Decode(data)
	end
}

define('base64', function(context)
	return Base64Table
end, 'table')

define('base64encode', function(context)
	-- Deliberately a distinct function object from base64.encode (matches Delta).
	return function(data)
		return base64Encode(data)
	end
end)

define('base64_encode', function(context)
	return function(data)
		return base64Encode(data)
	end
end)

define('base64decode', function(context)
	return function(data)
		return base64Decode(data)
	end
end)

define('base64_decode', function(context)
	return function(data)
		return base64Decode(data)
	end
end)

local function byteswap(value)
	value = value % 4294967296
	local b1 = math.floor(value / 16777216) % 256
	local b2 = math.floor(value / 65536) % 256
	local b3 = math.floor(value / 256) % 256
	local b4 = value % 256
	return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

local BitTable = {
	arshift = function(value, shift)
		shift = shift % 4294967296

		if shift >= 2147483648 then
			shift = shift - 4294967296
		end

		if shift < 0 then
			return lshift(value, -shift)
		end

		return arshift(value, shift)
	end,
	band = function(...)
		return band(...)
	end,
	bnot = function(value)
		return bnot(value)
	end,
	bor = function(...)
		return bor(...)
	end,
	btest = function(...)
		return btest(...)
	end,
	bxor = function(...)
		return bxor(...)
	end,
	byteswap = byteswap,
	countlz = function(value)
		return countlz(value)
	end,
	countrz = function(value)
		return countrz(value)
	end,
	extract = function(value, field, width)
		return extract(value, field, width)
	end,
	lrotate = function(value, shift)
		return lrotate(value, shift)
	end,
	lshift = function(value, shift)
		return lshift(value, shift)
	end,
	replace = function(value, field, width, replacement)
		return replacebits(value, field, width, replacement)
	end,
	rrotate = function(value, shift)
		return rrotate(value, shift)
	end,
	rshift = function(value, shift)
		return rshift(value, shift)
	end
}

define('bit', function(context)
	return BitTable
end, 'table')

-- SHA-256, used by crypt.hash and gethwid.
local Sha256K = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
}

local function rotr32(value, shift)
	return bor(rshift(value, shift), lshift(value, 32 - shift))
end

local function add32(...)
	local total = 0
	for index = 1, select('#', ...) do
		total = total + (select(index, ...) % 4294967296)
	end
	return total % 4294967296
end

local function sha256(message)
	message = tostring(message)

	local bytes = {string.byte(message, 1, #message)}
	local bitLength = #message * 8

	bytes[#bytes + 1] = 0x80
	while (#bytes % 64) ~= 56 do
		bytes[#bytes + 1] = 0
	end

	local high = math.floor(bitLength / 4294967296)
	local low = bitLength % 4294967296

	for shift = 24, 0, -8 do
		bytes[#bytes + 1] = math.floor(high / 2 ^ shift) % 256
	end
	for shift = 24, 0, -8 do
		bytes[#bytes + 1] = math.floor(low / 2 ^ shift) % 256
	end

	local h0, h1, h2, h3 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
	local h4, h5, h6, h7 = 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19

	for offset = 1, #bytes, 64 do
		local words = {}

		for index = 0, 15 do
			local base = offset + index * 4
			words[index] = bytes[base] * 16777216 + bytes[base + 1] * 65536 + bytes[base + 2] * 256 + bytes[base + 3]
		end

		for index = 16, 63 do
			local previous = words[index - 15]
			local nextOne = words[index - 2]
			local s0 = bxor(rotr32(previous, 7), rotr32(previous, 18), rshift(previous, 3))
			local s1 = bxor(rotr32(nextOne, 17), rotr32(nextOne, 19), rshift(nextOne, 10))
			words[index] = add32(words[index - 16], s0, words[index - 7], s1)
		end

		local a, b, c, d = h0, h1, h2, h3
		local e, f, g, h = h4, h5, h6, h7

		for index = 0, 63 do
			local s1 = bxor(rotr32(e, 6), rotr32(e, 11), rotr32(e, 25))
			local choose = bxor(band(e, f), band(bnot(e), g))
			local temp1 = add32(h, s1, choose, Sha256K[index + 1], words[index])
			local s0 = bxor(rotr32(a, 2), rotr32(a, 13), rotr32(a, 22))
			local majority = bxor(band(a, b), band(a, c), band(b, c))
			local temp2 = add32(s0, majority)

			h = g
			g = f
			f = e
			e = add32(d, temp1)
			d = c
			c = b
			b = a
			a = add32(temp1, temp2)
		end

		h0 = add32(h0, a)
		h1 = add32(h1, b)
		h2 = add32(h2, c)
		h3 = add32(h3, d)
		h4 = add32(h4, e)
		h5 = add32(h5, f)
		h6 = add32(h6, g)
		h7 = add32(h7, h)
	end

	local digest = string.format(
		'%08x%08x%08x%08x%08x%08x%08x%08x',
		h0, h1, h2, h3, h4, h5, h6, h7
	)

	return digest
end

local function hexToBytes(hex)
	return (hex:gsub('%x%x', function(byte)
		return string.char(tonumber(byte, 16))
	end))
end

local function hmacSha256(key, message)
	key = tostring(key)
	message = tostring(message)

	if #key > 64 then
		key = hexToBytes(sha256(key))
	end

	local padded = key
	if #padded < 64 then
		padded = padded..string.rep('\0', 64 - #padded)
	end

	local inner, outer = {}, {}

	for index = 1, 64 do
		local byte = padded:byte(index) or 0
		inner[index] = string.char(bxor(byte, 0x36))
		outer[index] = string.char(bxor(byte, 0x5c))
	end

	local innerDigest = hexToBytes(sha256(table.concat(inner)..message))
	local outerDigest = hexToBytes(sha256(table.concat(outer)..innerDigest))

	return base64Encode(outerDigest)
end

local function randomString(count)
	count = math.clamp(tonumber(count) or 1, 0, 512)

	local bytes = {}
	for index = 1, count do
		bytes[index] = string.char(math.random(0, 255))
	end

	return table.concat(bytes)
end

local CryptTable = {
	encrypt = function()
		error('Inhaler_Executor: AES encryption is not implemented', 2)
	end,
	decrypt = function()
		error('Inhaler_Executor: AES decryption is not implemented', 2)
	end,
	hash = function(data, algorithm, key)
		algorithm = tostring(algorithm or 'SHA256'):upper():gsub('%-', '')

		if algorithm == 'SHA256' then
			return sha256(data)
		end

		error('Inhaler_Executor: unsupported hash algorithm '..algorithm..' (SHA256 only)', 2)
	end,
	hmac = function(key, data, algorithm)
		algorithm = tostring(algorithm or 'SHA256'):upper():gsub('%-', '')

		if algorithm ~= 'SHA256' then
			error('Inhaler_Executor: unsupported HMAC algorithm '..algorithm..' (SHA256 only)', 2)
		end

		return hmacSha256(key, data)
	end,
	random = function(count)
		return randomString(count)
	end,
	generatekey = function()
		return base64Encode(randomString(32))
	end,
	generatebytes = function(count)
		return base64Encode(randomString(count))
	end,
	base64 = {
		encode = function(data)
			return base64Encode(data)
		end,
		decode = function(data)
			return base64Decode(data)
		end
	},
	base64encode = function(data)
		return base64Encode(data)
	end,
	base64decode = function(data)
		return base64Decode(data)
	end,
	lz4compress = function()
		error('Inhaler_Executor: lz4 compression is not implemented', 2)
	end,
	lz4decompress = function()
		error('Inhaler_Executor: lz4 decompression is not implemented', 2)
	end
}

define('crypt', function(context)
	return CryptTable
end, 'table')

local function unsupported(name)
	return function()
		error('Inhaler_Executor: '..name..' is not implemented', 2)
	end
end

define('lz4compress', function(context)
	return unsupported('lz4compress')
end)

define('lz4_compress', function(context)
	return unsupported('lz4_compress')
end)

define('lz4decompress', function(context)
	return unsupported('lz4decompress')
end)

define('lz4_decompress', function(context)
	return unsupported('lz4_decompress')
end)

define('zstdcompress', function(context)
	return unsupported('zstdcompress')
end)

define('zstd_compress', function(context)
	return unsupported('zstd_compress')
end)

define('zstddecompress', function(context)
	return unsupported('zstddecompress')
end)

define('zstd_decompress', function(context)
	return unsupported('zstd_decompress')
end)

InhalerExecutor.base64Encode = base64Encode
InhalerExecutor.base64Decode = base64Decode
InhalerExecutor.sha256 = sha256
InhalerExecutor.hmacSha256 = hmacSha256
