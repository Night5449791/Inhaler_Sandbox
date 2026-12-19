local genv = getgenv()
genv.__KX_CHECKPOINT1 = {"abc", "def", "https://example.invalid", 4}
print("hello", type(genv), typeof(Vector3.new(1,2,3)))
http_request({Url="https://example.invalid/x", Method="POST", Body="hi"})
writefile("x.txt", "saved")
local chunk = loadstring("return 1 + 1", "smoke-layer")
print("chunk", chunk and chunk())
