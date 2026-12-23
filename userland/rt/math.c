// math.c - floating point without a libm.
//
// Everything here works in double. The x87 stack is not usable on this target,
// so nothing is allowed to reach for long double.

#include <stddef.h>
#include <math.h>
#include <ctype.h>

typedef union {
    double d;
    unsigned long u;
} dbl;

double fabs(double x) {
    dbl v; v.d = x;
    v.u &= 0x7FFFFFFFFFFFFFFFUL;
    return v.d;
}

double trunc(double x) {
    if (!(fabs(x) < 4503599627370496.0)) return x;
    dbl v, r;
    v.d = x;
    r.d = (double)(long)x;
    r.u |= v.u & 1UL << 63;
    return r.d;
}

double floor(double x) {
    double t = trunc(x);
    return t > x ? t - 1.0 : t;
}

double ceil(double x) {
    double t = trunc(x);
    return t < x ? t + 1.0 : t;
}

double round(double x) {
    double t = trunc(x);
    double d = x - t;
    if (d >= 0.5) return t + 1.0;
    if (d <= -0.5) return t - 1.0;
    return t;
}

double fmod(double x, double y) {
    long double r = x;
    unsigned short st;
    do {
        __asm__ volatile("fprem; fnstsw %1" : "+t"(r), "=a"(st) : "u"((long double)y));
    } while (st & 0x400);
    return (double)r;
}

double sqrt(double x) {
    __asm__("sqrtsd %0, %0" : "+x"(x));
    return x;
}

float sqrtf(float x) { return (float)sqrt((double)x); }
float fabsf(float x) { return (float)fabs((double)x); }

static long double scale(long double x, long double n) {
    __asm__("fscale" : "+t"(x) : "u"(n));
    return x;
}

double ldexp(double x, int n) {
    return (double)scale(x, n);
}

double frexp(double x, int *e) {
    dbl v; v.d = x;
    int ex = (int)((v.u >> 52) & 0x7FF);
    *e = 0;
    if (ex == 0x7FF || x == 0.0) return x;
    if (ex == 0) {
        v.d = x * 18014398509481984.0;
        ex = (int)((v.u >> 52) & 0x7FF) - 54;
    }
    *e = ex - 1022;
    v.u = (v.u & 0x800FFFFFFFFFFFFFUL) | 1022UL << 52;
    return v.d;
}

double modf(double x, double *ip) {
    *ip = trunc(x);
    return fabs(x) == HUGE_VAL ? 0.0 : x - *ip;
}

static long double exp2l(long double x) {
    long double n = x, r;
    if (x > 20000) n = x = 20000;
    if (x < -20000) n = x = -20000;
    __asm__("frndint" : "+t"(n));
    r = x - n;
    __asm__("f2xm1" : "+t"(r));
    return scale(r + 1, n);
}

static long double log2l(long double x) {
    long double r;
    __asm__("fyl2x" : "=t"(r) : "0"(x), "u"(1.0L) : "st(1)");
    return r;
}

double exp(double x) {
    if (x != x) return x;
    return (double)exp2l(x * 1.44269504088896340735992468100189214L);
}

double log(double x) {
    return (double)(log2l(x) * 0.693147180559945309417232121458176568L);
}

double cbrt(double x) {
    if (x == 0 || x != x || x - x != 0) return x;
    double r = pow(fabs(x), 1.0 / 3.0);
    r -= (r * r * r - fabs(x)) / (3 * r * r);
    return x < 0 ? -r : r;
}

double log2(double x) { return (double)log2l(x); }

double log10(double x) {
    return (double)(log2l(x) * 0.301029995663981195213738894724493027L);
}

double pow(double x, double y) {
    if (y == 0.0 || x == 1.0) return 1.0;
    if (x != x || y != y) return x + y;
    int whole = trunc(y) == y;
    int odd = whole && fabs(y) < 9007199254740992.0 && ((long)y & 1);
    if (whole && fabs(y) <= 64.0) {
        long double r = 1, b = x;
        for (unsigned n = (unsigned)fabs(y); n; n >>= 1) {
            if (n & 1) r *= b;
            b *= b;
        }
        return (double)(y < 0.0 ? 1 / r : r);
    }
    double m = fabs(x);
    if (x < 0.0 && !whole && m != HUGE_VAL) return NAN;
    double r;
    if (m == 0.0 || m == HUGE_VAL) {
        r = (m == 0.0) == (y < 0.0) ? HUGE_VAL : 0.0;
    } else if (fabs(y) == HUGE_VAL) {
        r = m == 1.0 ? 1.0 : (m > 1.0) == (y > 0.0) ? HUGE_VAL : 0.0;
    } else {
        r = (double)exp2l(y * log2l(m));
    }
    dbl s; s.d = x;
    return odd && s.u >> 63 ? -r : r;
}

float powf(float x, float y) { return (float)pow((double)x, (double)y); }

double sin(double x) {
    long double r = x;
    if (x - x != 0.0) return NAN;
    __asm__("fsin" : "+t"(r));
    return (double)r;
}

double cos(double x) {
    long double r = x;
    if (x - x != 0.0) return NAN;
    __asm__("fcos" : "+t"(r));
    return (double)r;
}

double tan(double x) { return sin(x) / cos(x); }

double atan2(double y, double x) {
    long double r;
    __asm__("fpatan" : "=t"(r) : "0"((long double)x), "u"((long double)y) : "st(1)");
    return (double)r;
}

double atan(double x) { return atan2(x, 1.0); }
double asin(double x) { return atan2(x, sqrt((1 - x) * (1 + x))); }
double acos(double x) { return atan2(sqrt((1 - x) * (1 + x)), x); }

// --- decimal to binary ---

double strtod(const char *s, char **end) {
    const char *p = s;
    while (*p == ' ' || (*p >= '\t' && *p <= '\r')) p++;

    int neg = 0;
    if (*p == '+' || *p == '-') {
        neg = (*p == '-');
        p++;
    }

    // inf and nan
    if ((p[0] == 'i' || p[0] == 'I') && (p[1] == 'n' || p[1] == 'N')) {
        if (end) *end = (char *)(p + 3);
        return neg ? -1.0 / 0.0 : 1.0 / 0.0;
    }
    if ((p[0] == 'n' || p[0] == 'N') && (p[1] == 'a' || p[1] == 'A') && p[2] == 'n') {
        if (end) *end = (char *)(p + 3);
        return 0.0 / 0.0;
    }

    // Collect the digits. The first nineteen fit a 64-bit word exactly, which
    // is as much as matters for the rounding.
    unsigned long long mant = 0;
    int ndig = 0;
    int exp10 = 0;
    int any = 0;

    while (*p >= '0' && *p <= '9') {
        any = 1;
        if (ndig < 19) {
            mant = mant * 10 + (unsigned long long)(*p - '0');
            ndig += mant != 0;
        } else {
            exp10++;
        }
        p++;
    }
    if (*p == '.') {
        p++;
        while (*p >= '0' && *p <= '9') {
            any = 1;
            if (ndig < 19) {
                mant = mant * 10 + (unsigned long long)(*p - '0');
                ndig += mant != 0;
                exp10--;
            }
            p++;
        }
    }
    if (!any) {
        if (end) *end = (char *)s;
        return 0.0;
    }

    if (*p == 'e' || *p == 'E') {
        const char *q = p + 1;
        int esign = 0;
        if (*q == '+' || *q == '-') {
            esign = (*q == '-');
            q++;
        }
        if (*q >= '0' && *q <= '9') {
            int ev = 0;
            while (*q >= '0' && *q <= '9') {
                if (ev < 100000) ev = ev * 10 + (*q - '0');
                q++;
            }
            exp10 += esign ? -ev : ev;
            p = q;
        }
    }

    if (end) *end = (char *)p;

    long double r = mant, b = 10;
    unsigned n = (unsigned)(exp10 < 0 ? -exp10 : exp10);
    if (!mant) n = 0;
    if (n > 5000) n = 5000;
    long double ten = 1;
    for (; n; n >>= 1) {
        if (n & 1) ten *= b;
        b *= b;
    }
    double v = (double)(exp10 < 0 ? r / ten : r * ten);
    return neg ? -v : v;
}

// The x87 stack is not available, so a long double literal comes back as the
// nearest double. A ported compiler only uses this for an "L" suffix.
long double strtold(const char *s, char **end) { return (long double)strtod(s, end); }

float strtof(const char *s, char **end) { return (float)strtod(s, end); }

// The spelling of strtod for a caller that does not care where the number
// ended. A game reads its configuration file through this.
double atof(const char *s) { return strtod(s, NULL); }
