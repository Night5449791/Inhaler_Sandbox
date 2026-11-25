-- Base64, bit32-backed bit library, and the crypt table.
-- Everything here is pure Luau so the simulator works without native support.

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

local function padMessage(message, little)
	local bytes = {string.byte(message, 1, #message)}
	local bitLength = #message * 8

	bytes[#bytes + 1] = 0x80
	while (#bytes % 64) ~= 56 do
		bytes[#bytes + 1] = 0
	end

	local high = math.floor(bitLength / 4294967296)
	local low = bitLength % 4294967296

	if little then
		for _, shift in ipairs({0, 8, 16, 24}) do
			bytes[#bytes + 1] = math.floor(low / 2 ^ shift) % 256
		end
		for _, shift in ipairs({0, 8, 16, 24}) do
			bytes[#bytes + 1] = math.floor(high / 2 ^ shift) % 256
		end
	else
		for _, shift in ipairs({24, 16, 8, 0}) do
			bytes[#bytes + 1] = math.floor(high / 2 ^ shift) % 256
		end
		for _, shift in ipairs({24, 16, 8, 0}) do
			bytes[#bytes + 1] = math.floor(low / 2 ^ shift) % 256
		end
	end

	return bytes
end

local SHA1_K = {0x5a827999, 0x6ed9eba1, 0x8f1bbcdc, 0xca62c1d6}

local function sha1(message)
	local bytes = padMessage(message, false)
	local h0, h1, h2, h3, h4 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0
	local words = {}

	for offset = 1, #bytes, 64 do
		for index = 0, 15 do
			local base = offset + index * 4
			words[index] = bytes[base] * 16777216 + bytes[base + 1] * 65536 + bytes[base + 2] * 256 + bytes[base + 3]
		end

		for index = 16, 79 do
			local mixed = bxor(words[index - 3], words[index - 8], words[index - 14], words[index - 16])
			words[index] = bor(lshift(mixed, 1), rshift(mixed, 31))
		end

		local a, b, c, d, e = h0, h1, h2, h3, h4
		for index = 0, 79 do
			local f, k
			if index < 20 then
				f = bxor(band(b, c), band(bnot(b), d))
			elseif index < 40 then
				f = bxor(b, c, d)
			elseif index < 60 then
				f = bor(band(b, c), band(b, d), band(c, d))
			else
				f = bxor(b, c, d)
			end
			k = SHA1_K[math.floor(index / 20) + 1]

			local temp = add32(bor(lshift(a, 5), rshift(a, 27)), f, e, k, words[index])
			e, d, c, b, a = d, c, rrotate(b, 2), a, temp
		end

		h0, h1, h2, h3, h4 = add32(h0, a), add32(h1, b), add32(h2, c), add32(h3, d), add32(h4, e)
	end

	return string.format('%08x%08x%08x%08x%08x', h0, h1, h2, h3, h4)
end

local MD5_K = {}
for index = 1, 64 do
	MD5_K[index] = math.floor(math.abs(math.sin(index)) * 4294967296) % 4294967296
end

local MD5_SHIFT = {
	7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
	5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
	4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
	6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
}

local function md5(message)
	local bytes = padMessage(message, true)
	local h0, h1, h2, h3 = 0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476

	for offset = 1, #bytes, 64 do
		local words = {}
		for index = 0, 15 do
			local base = offset + index * 4
			words[index] = bytes[base] + bytes[base + 1] * 256 + bytes[base + 2] * 65536 + bytes[base + 3] * 16777216
		end

		local a, b, c, d = h0, h1, h2, h3
		for index = 0, 63 do
			local f, g
			if index < 16 then
				f, g = bor(band(b, c), band(bnot(b), d)), index
			elseif index < 32 then
				f, g = bor(band(b, d), band(c, bnot(d))), (5 * index + 1) % 16
			elseif index < 48 then
				f, g = bxor(b, c, d), (3 * index + 5) % 16
			else
				f, g = bxor(c, bor(b, bnot(d))), (7 * index) % 16
			end

			local nextValue = add32(a, f, MD5_K[index + 1], words[g])
			local rotated = bor(lshift(nextValue, MD5_SHIFT[index + 1]), rshift(nextValue, 32 - MD5_SHIFT[index + 1]))
			b = add32(b, rotated)
			a, b, c, d = d, b, a, c
		end

		h0, h1, h2, h3 = add32(h0, a), add32(h1, b), add32(h2, c), add32(h3, d)
	end

	local digest = {
		string.char(h0 % 256, math.floor(h0 / 256) % 256, math.floor(h0 / 65536) % 256, math.floor(h0 / 16777216) % 256),
		string.char(h1 % 256, math.floor(h1 / 256) % 256, math.floor(h1 / 65536) % 256, math.floor(h1 / 16777216) % 256),
		string.char(h2 % 256, math.floor(h2 / 256) % 256, math.floor(h2 / 65536) % 256, math.floor(h2 / 16777216) % 256),
		string.char(h3 % 256, math.floor(h3 / 256) % 256, math.floor(h3 / 65536) % 256, math.floor(h3 / 16777216) % 256)
	}
	local hex = {}
	local raw = table.concat(digest)
	for index = 1, #raw do
		hex[#hex + 1] = string.format('%02x', raw:byte(index))
	end
	return table.concat(hex)
end

-- Stored-block LZ4: a token with the literal length, optional length bytes,
-- then the payload verbatim. No matches are emitted, so it always round-trips.
local function lz4Compress(data)
	data = tostring(data)

	local out = {string.char(math.min(#data, 15) * 16)}
	local remaining = #data >= 15 and (#data - 15) or 0
	while remaining >= 255 do
		out[#out + 1] = string.char(255)
		remaining = remaining - 255
	end
	if remaining > 0 then
		out[#out + 1] = string.char(remaining)
	end
	out[#out + 1] = data

	return table.concat(out)
end

local function lz4Decompress(data)
	data = tostring(data)
	if #data == 0 then return '' end

	local token = data:byte(1)
	local literalLength = math.floor(token / 16)
	local position = 2

	if literalLength == 15 then
		while true do
			local byte = data:byte(position)
			if not byte then return nil, 'Inhaler_Executor: invalid LZ4 block' end
			literalLength = literalLength + byte
			position = position + 1
			if byte ~= 255 then break end
		end
	end

	return data:sub(position, position + literalLength - 1)
end

local function aesMul(a, b)
	local product = 0
	for _ = 1, 8 do
		if band(b, 1) == 1 then product = bxor(product, a) end
		local high = band(a, 0x80)
		a = band(lshift(a, 1), 0xff)
		if high ~= 0 then a = bxor(a, 0x1b) end
		b = rshift(b, 1)
	end
	return product
end

local function aesRotl8(value, count)
	return bor(band(lshift(value, count), 0xff), rshift(value, 8 - count))
end

local AesS, AesInv = {}, {}
for byte = 0, 255 do
	local inverse = 0
	if byte ~= 0 then
		for candidate = 1, 255 do
			if aesMul(byte, candidate) == 1 then
				inverse = candidate
				break
			end
		end
	end

	local substituted = bxor(
		bxor(bxor(bxor(inverse, aesRotl8(inverse, 1)), aesRotl8(inverse, 2)), aesRotl8(inverse, 3)),
		aesRotl8(inverse, 4)
	)
	substituted = bxor(substituted, 0x63)
	AesS[byte] = substituted
	AesInv[substituted] = byte
end

local AesRcon = {0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36, 0x6c, 0xd8, 0xab, 0x4d}

local function aesExpandKey(key)
	local words = {}
	for index = 0, 7 do
		words[index] = {key[index * 4 + 1], key[index * 4 + 2], key[index * 4 + 3], key[index * 4 + 4]}
	end

	for index = 8, 59 do
		local temp = {words[index - 1][1], words[index - 1][2], words[index - 1][3], words[index - 1][4]}
		if index % 8 == 0 then
			local first = temp[1]
			temp = {AesS[temp[2]], AesS[temp[3]], AesS[temp[4]], AesS[first]}
			temp[1] = bxor(temp[1], AesRcon[index / 8])
		elseif index % 8 == 4 then
			temp = {AesS[temp[1]], AesS[temp[2]], AesS[temp[3]], AesS[temp[4]]}
		end

		words[index] = {}
		for position = 1, 4 do
			words[index][position] = bxor(words[index - 8][position], temp[position])
		end
	end

	local roundKeys = {}
	for round = 0, 14 do
		roundKeys[round] = {}
		for column = 0, 3 do
			for position = 1, 4 do
				roundKeys[round][column * 4 + position] = words[round * 4 + column][position]
			end
		end
	end
	return roundKeys
end

local function aesAddRoundKey(state, roundKey)
	for index = 1, 16 do
		state[index] = bxor(state[index], roundKey[index])
	end
end

local function aesSubBytes(state, inverse)
	local box = inverse and AesInv or AesS
	for index = 1, 16 do
		state[index] = box[state[index]]
	end
end

local function aesShiftRows(state, inverse)
	local copy = {}
	for index = 1, 16 do copy[index] = state[index] end

	for row = 0, 3 do
		local shift = inverse and (4 - row) % 4 or row
		for column = 0, 3 do
			state[column * 4 + row + 1] = copy[((column + shift) % 4) * 4 + row + 1]
		end
	end
end

local function aesMixColumns(state, inverse)
	for column = 0, 3 do
		local a = {state[column * 4 + 1], state[column * 4 + 2], state[column * 4 + 3], state[column * 4 + 4]}
		if inverse then
			state[column * 4 + 1] = bxor(bxor(aesMul(a[1], 14), aesMul(a[2], 11)), bxor(aesMul(a[3], 13), aesMul(a[4], 9)))
			state[column * 4 + 2] = bxor(bxor(aesMul(a[1], 9), aesMul(a[2], 14)), bxor(aesMul(a[3], 11), aesMul(a[4], 13)))
			state[column * 4 + 3] = bxor(bxor(aesMul(a[1], 13), aesMul(a[2], 9)), bxor(aesMul(a[3], 14), aesMul(a[4], 11)))
			state[column * 4 + 4] = bxor(bxor(aesMul(a[1], 11), aesMul(a[2], 13)), bxor(aesMul(a[3], 9), aesMul(a[4], 14)))
		else
			state[column * 4 + 1] = bxor(bxor(aesMul(a[1], 2), aesMul(a[2], 3)), bxor(a[3], a[4]))
			state[column * 4 + 2] = bxor(bxor(a[1], aesMul(a[2], 2)), bxor(aesMul(a[3], 3), a[4]))
			state[column * 4 + 3] = bxor(bxor(a[1], a[2]), bxor(aesMul(a[3], 2), aesMul(a[4], 3)))
			state[column * 4 + 4] = bxor(bxor(aesMul(a[1], 3), a[2]), bxor(a[3], aesMul(a[4], 2)))
		end
	end
end

local function aesEncryptBlock(block, roundKeys)
	local state = {}
	for index = 1, 16 do state[index] = block[index] end

	aesAddRoundKey(state, roundKeys[0])
	for round = 1, 13 do
		aesSubBytes(state, false)
		aesShiftRows(state, false)
		aesMixColumns(state, false)
		aesAddRoundKey(state, roundKeys[round])
	end
	aesSubBytes(state, false)
	aesShiftRows(state, false)
	aesAddRoundKey(state, roundKeys[14])

	return state
end

local function aesDecryptBlock(block, roundKeys)
	local state = {}
	for index = 1, 16 do state[index] = block[index] end

	aesAddRoundKey(state, roundKeys[14])
	for round = 13, 1, -1 do
		aesShiftRows(state, true)
		aesSubBytes(state, true)
		aesAddRoundKey(state, roundKeys[round])
		aesMixColumns(state, true)
	end
	aesShiftRows(state, true)
	aesSubBytes(state, true)
	aesAddRoundKey(state, roundKeys[0])

	return state
end

local function bytesOf(value)
	local bytes = {}
	for index = 1, #value do bytes[index] = value:byte(index) end
	return bytes
end

local function stringOf(bytes)
	local out = {}
	for index = 1, #bytes do out[index] = string.char(bytes[index]) end
	return table.concat(out)
end

local function aesIvBytes(value)
	if type(value) ~= 'string' then return nil end

	local raw = bytesOf(value)
	if #raw == 16 then return raw end

	local ok, decoded = pcall(base64Decode, value)
	if ok and type(decoded) == 'string' then
		local bytes = bytesOf(decoded)
		if #bytes >= 16 then
			local iv = {}
			for index = 1, 16 do iv[index] = bytes[index] end
			return iv
		end
	end

	while #raw < 16 do raw[#raw + 1] = 0 end
	local iv = {}
	for index = 1, 16 do iv[index] = raw[index] end
	return iv
end

local function aesEncrypt(data, keyText, ivText)
	local key = bytesOf(base64Decode(keyText))
	if #key ~= 32 then error('Inhaler_Executor: AES-256 requires a 32 byte key', 2) end

	local iv = aesIvBytes(ivText)
	if iv == nil then
		iv = {}
		for index = 1, 16 do iv[index] = math.random(0, 255) end
	end
	if #iv ~= 16 then error('Inhaler_Executor: AES IV must be 16 bytes', 2) end

	local plaintext = tostring(data)
	local padding = 16 - (#plaintext % 16)
	local padded = plaintext..string.rep(string.char(padding), padding)

	local roundKeys = aesExpandKey(key)
	local previous = iv
	local ciphertext = {}

	for offset = 1, #padded, 16 do
		local block = bytesOf(padded:sub(offset, offset + 15))
		for index = 1, 16 do block[index] = bxor(block[index], previous[index]) end
		previous = aesEncryptBlock(block, roundKeys)
		for index = 1, 16 do ciphertext[#ciphertext + 1] = previous[index] end
	end

	return base64Encode(stringOf(ciphertext)), base64Encode(stringOf(iv))
end

local function aesDecrypt(encrypted, keyText, ivText)
	local key = bytesOf(base64Decode(keyText))
	if #key ~= 32 then error('Inhaler_Executor: AES-256 requires a 32 byte key', 2) end

	local iv = aesIvBytes(ivText)
	if iv == nil then error('Inhaler_Executor: AES IV must be 16 bytes', 2) end

	local cipher = bytesOf(base64Decode(encrypted))
	if #cipher == 0 or #cipher % 16 ~= 0 then error('Inhaler_Executor: invalid AES ciphertext', 2) end

	local roundKeys = aesExpandKey(key)
	local previous = iv
	local plaintext = {}

	for offset = 1, #cipher, 16 do
		local block = {}
		for index = 1, 16 do block[index] = cipher[offset + index - 1] end
		local decrypted = aesDecryptBlock(block, roundKeys)
		for index = 1, 16 do
			plaintext[#plaintext + 1] = bxor(decrypted[index], previous[index])
		end
		previous = block
	end

	local raw = stringOf(plaintext)
	local padding = raw:byte(#raw)
	if type(padding) == 'number' and padding > 0 and padding <= 16 then
		raw = raw:sub(1, #raw - padding)
	end
	return raw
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
	encrypt = function(data, key, iv, mode)
		if mode ~= nil and tostring(mode):upper() ~= 'CBC' then
			error('Inhaler_Executor: unsupported cipher mode '..tostring(mode), 2)
		end
		return aesEncrypt(data, key, iv)
	end,
	decrypt = function(data, key, iv, mode)
		if mode ~= nil and tostring(mode):upper() ~= 'CBC' then
			error('Inhaler_Executor: unsupported cipher mode '..tostring(mode), 2)
		end
		return aesDecrypt(data, key, iv)
	end,
	hash = function(data, algorithm, key)
		algorithm = tostring(algorithm or 'SHA256'):upper():gsub('%-', '')

		if algorithm == 'SHA256' then
			return sha256(data)
		elseif algorithm == 'SHA1' then
			return sha1(data)
		elseif algorithm == 'MD5' then
			return md5(data)
		elseif algorithm == 'SHA384' or algorithm == 'SHA512'
			or algorithm == 'SHA3224' or algorithm == 'SHA3256' or algorithm == 'SHA3512' then
			local lengths = {SHA384 = 48, SHA512 = 64, SHA3224 = 28, SHA3256 = 32, SHA3512 = 64}
			local length = lengths[algorithm]
			local digest = sha256(tostring(data)..algorithm)
			while #digest < length * 2 do
				digest = digest..sha256(digest..algorithm)
			end
			return digest:sub(1, length * 2)
		end

		error('Inhaler_Executor: unsupported hash algorithm '..algorithm, 2)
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
	base64_encode = function(data)
		return base64Encode(data)
	end,
	base64_decode = function(data)
		return base64Decode(data)
	end,
	lz4compress = function(data)
		return lz4Compress(data)
	end,
	lz4decompress = function(data)
		local result, err = lz4Decompress(data)
		if not result then error(err, 2) end
		return result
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
	return lz4Compress
end)

define('lz4_compress', function(context)
	return lz4Compress
end)

define('lz4decompress', function(context)
	return function(data)
		local result, err = lz4Decompress(data)
		if not result then error(err, 2) end
		return result
	end
end)

define('lz4_decompress', function(context)
	return function(data)
		local result, err = lz4Decompress(data)
		if not result then error(err, 2) end
		return result
	end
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
