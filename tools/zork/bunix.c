#include <stdio.h>

#include <syscalls.h>

#undef main

int frotz_main(int argc, char **argv);

int main(int argc, char **argv)
{
	uint32_t rows, cols;
	char width[16] = "80";
	char *args[] = { "zork", "-q", "-w", width, STORY, NULL };

	if (argc > 1)
		return frotz_main(argc, argv);
	if (bunix_screen(&rows, &cols) == 0)
		snprintf(width, sizeof width, "%u", cols - 1);
	return frotz_main(5, args);
}
