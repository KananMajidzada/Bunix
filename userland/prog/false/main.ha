use rt;

// Does nothing, unsuccessfully.
export @symbol("main") fn main() void = {
	rt::exit_with(1);
};
