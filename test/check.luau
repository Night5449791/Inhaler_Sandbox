local report = InhalerExecutor.selftest()

print(('selftest: ok=%s passed=%d failed=%d'):format(tostring(report.ok), report.passed, report.failed))

for label, message in report.failures do
	print(('  FAIL %s: %s'):format(label, message))
end

if report.passed < 17 then
	error(('selftest ran too few checks: %d'):format(report.passed), 0)
end

if not report.ok then
	error('selftest failed', 0)
end
