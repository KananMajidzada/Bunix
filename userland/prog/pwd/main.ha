use rt;

// Prints the working directory.
export @symbol("main") fn main() void = {
	rt::println(rt::getcwd());
};
