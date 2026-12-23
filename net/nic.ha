export type nicdev = struct {
	name: str,
	mac: [6]u8,
	link: *fn() bool,
	tx: *fn(frame: []u8) bool,
	poll: *fn() size,
};

const probes: [_]*fn() (*nicdev | void) = [
	&e1000_probe,
];

let nic: nullable *nicdev = null;

export fn nic_init() bool = {
	for (let i = 0z; i < len(probes); i += 1) {
		match (probes[i]()) {
		case let d: *nicdev =>
			nic = d;
			return true;
		case void => void;
		};
	};
	return false;
};

export fn nic_present() bool = nic != null;

export fn nic_name() str = {
	match (nic) {
	case let d: *nicdev =>
		return d.name;
	case null =>
		return "none";
	};
};

export fn nic_link() bool = {
	match (nic) {
	case let d: *nicdev =>
		return d.link();
	case null =>
		return false;
	};
};

export fn nic_mac(i: size) u8 = {
	match (nic) {
	case let d: *nicdev =>
		return if (i < len(d.mac)) d.mac[i] else 0;
	case null =>
		return 0;
	};
};

export fn nic_tx(frame: []u8) bool = {
	match (nic) {
	case let d: *nicdev =>
		return d.link() && d.tx(frame);
	case null =>
		return false;
	};
};

export fn nic_poll() size = {
	match (nic) {
	case let d: *nicdev =>
		return d.poll();
	case null =>
		return 0;
	};
};
