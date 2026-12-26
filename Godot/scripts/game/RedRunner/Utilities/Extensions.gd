## Extensions.cs 的移植（只有 ToLength：分数 × 0.1 显示成「N m」或「NN.NN km」）。
class_name Extensions

const modifier := 0.1

static func ToLength(value: float) -> String:
	value = value * modifier
	if is_zero_approx(value):
		return "0 m"
	if value > 1000.0:
		var v := value / 1000.0
		var s := "%.2f" % v
		if v < 10.0:
			s = "0" + s
		return s + " km"
	# C# ToString("0")：四舍五入（远离 0）
	return str(int(signf(value) * floorf(absf(value) + 0.5))) + " m"
