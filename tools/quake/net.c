#include <netdb.h>
#include <netinet/in.h>
#include <string.h>
#include <syscalls.h>

#include "quakedef.h"
#include "net_loop.h"

#define HEADER 8
#define PACKET (HEADER + MAX_DATAGRAM)
#define WAITING 64

struct peer {
	short family;
	unsigned short port;
	unsigned int ip;
};

static struct {
	struct peer from;
	int size;
	byte data[PACKET];
} waiting[WAITING];

static int listener = -1;
static int finder = -1;

extern qboolean m_return_onerror;
extern int m_return_state;
extern int m_state;
extern char m_return_reason[32];

static struct peer *peer_of(qsocket_t *s)
{
	return (struct peer *)&s->addr;
}

static unsigned int get32(const byte *p)
{
	return (unsigned int)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3];
}

static void put32(byte *p, unsigned int v)
{
	p[0] = v >> 24;
	p[1] = v >> 16;
	p[2] = v >> 8;
	p[3] = v;
}

static char *name_of(const struct peer *p)
{
	return va("%d.%d.%d.%d:%d", p->ip >> 24, p->ip >> 16 & 255,
		p->ip >> 8 & 255, p->ip & 255, p->port);
}

static int same(const struct peer *a, const struct peer *b)
{
	return a->ip == b->ip && a->port == b->port;
}

static int transmit(int sock, const byte *data, int size, const struct peer *to)
{
	return bunix_sendto(sock, data, size, to->ip, to->port) == size;
}

static int receive(int sock, byte *data, struct peer *from)
{
	long n;

	from->family = AF_INET;
	while ((n = bunix_recvfrom(sock, data, PACKET, &from->ip, &from->port))
			>= 0)
		if (n >= 4)
			return (int)n;
	return 0;
}

static void collect(void)
{
	int i;

	for (i = 0; i < WAITING && listener >= 0; i++)
		if (!waiting[i].size && !(waiting[i].size = receive(listener,
				waiting[i].data, &waiting[i].from)))
			break;
}

static int next_packet(qsocket_t *s, byte *data)
{
	struct peer from;
	int i, n;

	if (s->socket != listener) {
		while ((n = receive(s->socket, data, &from)))
			if (same(&from, peer_of(s)))
				return n;
		return 0;
	}
	collect();
	for (i = 0; i < WAITING; i++) {
		if (!waiting[i].size || !same(&waiting[i].from, peer_of(s))
				|| get32(waiting[i].data) & NETFLAG_CTL)
			continue;
		n = waiting[i].size;
		memcpy(data, waiting[i].data, n);
		waiting[i].size = 0;
		return n;
	}
	return 0;
}

static void begin(sizebuf_t *b, byte *data, int kind)
{
	memset(b, 0, sizeof *b);
	b->data = data;
	b->maxsize = PACKET;
	MSG_WriteLong(b, 0);
	MSG_WriteByte(b, kind);
}

static void finish(int sock, sizebuf_t *b, const struct peer *to)
{
	put32(b->data, NETFLAG_CTL | b->cursize);
	transmit(sock, b->data, b->cursize, to);
}

static int control(const byte *data, int size)
{
	unsigned int head = get32(data);

	if (size < 5 || !(head & NETFLAG_CTL)
			|| (head & NETFLAG_LENGTH_MASK) != (unsigned int)size)
		return -1;
	SZ_Clear(&net_message);
	SZ_Write(&net_message, data, size);
	MSG_BeginReading();
	MSG_ReadLong();
	return MSG_ReadByte();
}

static void refuse(const struct peer *to, char *why)
{
	byte data[PACKET];
	sizebuf_t b;

	begin(&b, data, CCREP_REJECT);
	MSG_WriteString(&b, why);
	finish(listener, &b, to);
}

static void accept_peer(const struct peer *to)
{
	byte data[PACKET];
	sizebuf_t b;

	begin(&b, data, CCREP_ACCEPT);
	MSG_WriteLong(&b, net_hostport);
	finish(listener, &b, to);
}

static void describe(const struct peer *to)
{
	byte data[PACKET];
	sizebuf_t b;

	begin(&b, data, CCREP_SERVER_INFO);
	MSG_WriteString(&b, my_tcpip_address);
	MSG_WriteString(&b, hostname.string);
	MSG_WriteString(&b, sv.name);
	MSG_WriteByte(&b, net_activeconnections);
	MSG_WriteByte(&b, svs.maxclients);
	MSG_WriteByte(&b, NET_PROTOCOL_VERSION);
	finish(listener, &b, to);
}

static qsocket_t *welcome(const struct peer *from, const byte *data, int size)
{
	qsocket_t *s;
	int kind = control(data, size);

	if ((kind != CCREQ_CONNECT && kind != CCREQ_SERVER_INFO)
			|| strcmp(MSG_ReadString(), "QUAKE") != 0)
		return NULL;
	if (kind == CCREQ_SERVER_INFO) {
		if (sv.active)
			describe(from);
		return NULL;
	}
	if (MSG_ReadByte() != NET_PROTOCOL_VERSION) {
		refuse(from, "Incompatible version.\n");
		return NULL;
	}
	for (s = net_activeSockets; s; s = s->next) {
		if (s->driver != net_driverlevel || !same(from, peer_of(s)))
			continue;
		if (net_time - s->connecttime < 2)
			accept_peer(from);
		else
			NET_Close(s);
		return NULL;
	}
	s = NET_NewQSocket();
	if (!s) {
		refuse(from, "Server is full.\n");
		return NULL;
	}
	s->socket = listener;
	*peer_of(s) = *from;
	strcpy(s->address, name_of(from));
	accept_peer(from);
	return s;
}

static qsocket_t *check_new(void)
{
	qsocket_t *s;
	int i;

	collect();
	for (i = 0; i < WAITING; i++) {
		int size = waiting[i].size;

		if (!size)
			continue;
		if (get32(waiting[i].data) & NETFLAG_CTL) {
			waiting[i].size = 0;
			s = welcome(&waiting[i].from, waiting[i].data, size);
			if (s)
				return s;
			continue;
		}
		for (s = net_activeSockets; s; s = s->next)
			if (s->socket == listener
					&& same(&waiting[i].from, peer_of(s)))
				break;
		if (!s)
			waiting[i].size = 0;
	}
	return NULL;
}

static void send_part(qsocket_t *s, qboolean again)
{
	byte data[PACKET];
	int size = s->sendMessageLength < MAX_DATAGRAM ? s->sendMessageLength
		: MAX_DATAGRAM;
	int end = s->sendMessageLength <= MAX_DATAGRAM ? NETFLAG_EOM : 0;

	if (!again)
		s->sendSequence++;
	put32(data, (HEADER + size) | NETFLAG_DATA | end);
	put32(data + 4, s->sendSequence - 1);
	memcpy(data + HEADER, s->sendMessage, size);
	s->sendNext = false;
	transmit(s->socket, data, HEADER + size, peer_of(s));
	s->lastSendTime = net_time;
}

static int send_message(qsocket_t *s, sizebuf_t *data)
{
	if (data->cursize == 0 || data->cursize > NET_MAXMESSAGE || !s->canSend)
		return -1;
	memcpy(s->sendMessage, data->data, data->cursize);
	s->sendMessageLength = data->cursize;
	s->canSend = false;
	send_part(s, false);
	return 1;
}

static int send_unreliable(qsocket_t *s, sizebuf_t *data)
{
	byte packet[PACKET];

	if (data->cursize == 0 || data->cursize > MAX_DATAGRAM)
		return -1;
	put32(packet, (HEADER + data->cursize) | NETFLAG_UNRELIABLE);
	put32(packet + 4, s->unreliableSendSequence++);
	memcpy(packet + HEADER, data->data, data->cursize);
	transmit(s->socket, packet, HEADER + data->cursize, peer_of(s));
	return 1;
}

static void acknowledged(qsocket_t *s, unsigned int sequence)
{
	if (sequence != s->sendSequence - 1 || sequence != s->ackSequence)
		return;
	s->ackSequence++;
	s->sendMessageLength -= MAX_DATAGRAM;
	if (s->sendMessageLength > 0) {
		memmove(s->sendMessage, s->sendMessage + MAX_DATAGRAM,
			s->sendMessageLength);
		s->sendNext = true;
	} else {
		s->sendMessageLength = 0;
		s->canSend = true;
	}
}

static int get_message(qsocket_t *s)
{
	byte data[PACKET], ack[HEADER];
	int size, result = 0;

	if (!s->canSend && net_time - s->lastSendTime > 1.0)
		send_part(s, true);
	while (!result && (size = next_packet(s, data))) {
		unsigned int head = get32(data), sequence;

		if (size < HEADER || head & NETFLAG_CTL
				|| (head & NETFLAG_LENGTH_MASK) != (unsigned int)size)
			continue;
		sequence = get32(data + 4);
		size -= HEADER;
		if (head & NETFLAG_UNRELIABLE) {
			if (sequence < s->unreliableReceiveSequence)
				continue;
			s->unreliableReceiveSequence = sequence + 1;
			SZ_Clear(&net_message);
			SZ_Write(&net_message, data + HEADER, size);
			result = 2;
		} else if (head & NETFLAG_ACK) {
			acknowledged(s, sequence);
		} else if (head & NETFLAG_DATA) {
			put32(ack, HEADER | NETFLAG_ACK);
			put32(ack + 4, sequence);
			transmit(s->socket, ack, HEADER, peer_of(s));
			if (sequence != s->receiveSequence)
				continue;
			s->receiveSequence++;
			if (s->receiveMessageLength + size > net_message.maxsize)
				return -1;
			memcpy(s->receiveMessage + s->receiveMessageLength,
				data + HEADER, size);
			s->receiveMessageLength += size;
			if (head & NETFLAG_EOM) {
				SZ_Clear(&net_message);
				SZ_Write(&net_message, s->receiveMessage,
					s->receiveMessageLength);
				s->receiveMessageLength = 0;
				result = 1;
			}
		}
	}
	if (s->sendNext)
		send_part(s, false);
	return result;
}

static qboolean can_send(qsocket_t *s)
{
	if (s->sendNext)
		send_part(s, false);
	return s->canSend;
}

static qboolean can_send_unreliable(qsocket_t *s)
{
	(void)s;
	return true;
}

static int open_port(int port)
{
	unsigned long s = bunix_socket(2);

	if (s == ~0ul)
		return -1;
	if (!bunix_bind(s, 0, port)) {
		bunix_sockclose(s);
		return -1;
	}
	return (int)s;
}

static void close_socket(qsocket_t *s)
{
	if (s->socket != listener)
		bunix_sockclose(s->socket);
}

static void set_listen(qboolean on)
{
	if (on && listener < 0) {
		listener = open_port(net_hostport);
		if (listener < 0)
			Con_Printf("cannot open port %d\n", net_hostport);
	} else if (!on && listener >= 0) {
		bunix_sockclose(listener);
		listener = -1;
	}
}

static qboolean resolve(char *host, struct peer *to)
{
	char name[NET_NAMELEN];
	struct hostent *found;
	char *port;

	if (strlen(host) >= sizeof name)
		return false;
	strcpy(name, host);
	port = strchr(name, ':');
	if (port)
		*port++ = 0;
	found = gethostbyname(name);
	if (!found)
		return false;
	to->family = AF_INET;
	memcpy(&to->ip, found->h_addr_list[0], 4);
	to->port = port ? Q_atoi(port) : net_hostport;
	return true;
}

static qsocket_t *give_up(qsocket_t *s, char *why)
{
	Con_Printf("%s\n", why);
	snprintf(m_return_reason, sizeof m_return_reason, "%s", why);
	if (s) {
		bunix_sockclose(s->socket);
		NET_FreeQSocket(s);
	}
	if (m_return_onerror) {
		key_dest = key_menu;
		m_state = m_return_state;
		m_return_onerror = false;
	}
	return NULL;
}

static qsocket_t *connect_to(char *host)
{
	byte data[PACKET];
	struct peer to, from;
	sizebuf_t b;
	qsocket_t *s;
	double start;
	int try, size, kind;

	if (!resolve(host, &to))
		return give_up(NULL, "Unknown host");
	s = NET_NewQSocket();
	if (!s)
		return NULL;
	s->socket = open_port(0);
	if (s->socket < 0) {
		NET_FreeQSocket(s);
		return NULL;
	}
	*peer_of(s) = to;
	for (try = 0; try < 3; try++) {
		Con_Printf(try ? "still trying...\n" : "trying...\n");
		SCR_UpdateScreen();
		begin(&b, data, CCREQ_CONNECT);
		MSG_WriteString(&b, "QUAKE");
		MSG_WriteByte(&b, NET_PROTOCOL_VERSION);
		finish(s->socket, &b, &to);
		start = SetNetTime();
		while (SetNetTime() - start < 2.5) {
			size = receive(s->socket, data, &from);
			if (!size) {
				bunix_sleep_ms(5, NULL);
				continue;
			}
			if (!same(&from, &to))
				continue;
			kind = control(data, size);
			if (kind == CCREP_REJECT)
				return give_up(s, MSG_ReadString());
			if (kind != CCREP_ACCEPT)
				continue;
			peer_of(s)->port = MSG_ReadLong();
			strcpy(s->address, name_of(peer_of(s)));
			s->lastMessageTime = net_time;
			m_return_onerror = false;
			Con_Printf("Connection accepted\n");
			return s;
		}
	}
	return give_up(s, "No Response");
}

static void search(qboolean send)
{
	byte data[PACKET];
	struct peer from, all = { AF_INET, net_hostport, 0xFFFFFFFF };
	sizebuf_t b;
	int size, i;

	if (finder < 0 && (finder = open_port(0)) < 0)
		return;
	if (send) {
		begin(&b, data, CCREQ_SERVER_INFO);
		MSG_WriteString(&b, "QUAKE");
		MSG_WriteByte(&b, NET_PROTOCOL_VERSION);
		finish(finder, &b, &all);
	}
	while ((size = receive(finder, data, &from))
			&& hostCacheCount < HOSTCACHESIZE) {
		hostcache_t *h = &hostcache[hostCacheCount];

		if (control(data, size) != CCREP_SERVER_INFO)
			continue;
		for (i = 0; i < hostCacheCount; i++)
			if (same(&from, (struct peer *)&hostcache[i].addr))
				break;
		if (i < hostCacheCount)
			continue;
		MSG_ReadString();
		snprintf(h->name, sizeof h->name, "%s", MSG_ReadString());
		snprintf(h->map, sizeof h->map, "%s", MSG_ReadString());
		h->users = MSG_ReadByte();
		h->maxusers = MSG_ReadByte();
		h->driver = net_driverlevel;
		memcpy(&h->addr, &from, sizeof from);
		snprintf(h->cname, sizeof h->cname, "%s", name_of(&from));
		hostCacheCount++;
	}
}

static int start(void)
{
	int s = open_port(0);

	if (s < 0)
		return -1;
	bunix_sockclose(s);
	tcpipAvailable = true;
	strcpy(my_tcpip_address, "UDP");
	return 0;
}

static void stop(void)
{
	set_listen(false);
	if (finder >= 0)
		bunix_sockclose(finder);
	finder = -1;
}

net_driver_t net_drivers[MAX_NET_DRIVERS] = {
	{ "Loopback", false, Loop_Init, Loop_Listen, Loop_SearchForHosts,
	  Loop_Connect, Loop_CheckNewConnections, Loop_GetMessage,
	  Loop_SendMessage, Loop_SendUnreliableMessage, Loop_CanSendMessage,
	  Loop_CanSendUnreliableMessage, Loop_Close, Loop_Shutdown },
	{ "Datagram", false, start, set_listen, search, connect_to, check_new,
	  get_message, send_message, send_unreliable, can_send,
	  can_send_unreliable, close_socket, stop },
};
int net_numdrivers = 2;

net_landriver_t net_landrivers[MAX_NET_DRIVERS];
int net_numlandrivers = 0;
