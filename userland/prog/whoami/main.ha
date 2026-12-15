use rt;

// Prints who is running things.
export @symbol("main") fn main() void = {
	rt::println("root");
};
