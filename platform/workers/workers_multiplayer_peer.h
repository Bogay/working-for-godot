/**************************************************************************/
/*  workers_multiplayer_peer.h                                            */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/

#pragma once

#include "core/templates/hash_set.h"
#include "core/templates/list.h"
#include "core/templates/vector.h"
#include "scene/main/multiplayer_peer.h"

class WorkersMultiplayerPeer : public MultiplayerPeer {
	GDCLASS(WorkersMultiplayerPeer, MultiplayerPeer);

public:
	enum OutgoingEventKind : int32_t {
		OUTGOING_PACKET = 0,
		OUTGOING_CLOSE = 1,
	};

private:
	struct InboundEvent {
		enum Kind {
			CONNECT,
			DISCONNECT,
		};
		Kind kind = CONNECT;
		int32_t peer_id = 0;
	};

	struct Packet {
		int32_t source = 0;
		Vector<uint8_t> data;
	};

	struct OutgoingEvent {
		int32_t kind = OUTGOING_PACKET;
		int32_t peer_id = 0;
		Vector<uint8_t> data;
	};

	ConnectionStatus connection_status = CONNECTION_DISCONNECTED;
	int unique_id = 0;
	int target_peer = 0;

	HashSet<int32_t> connected_peers;
	List<InboundEvent> pending_events;
	List<Packet> incoming_packets;
	Packet current_packet;

	List<OutgoingEvent> outgoing_events;
	OutgoingEvent popped_event;

	void _enqueue_outgoing_packet(int32_t p_peer_id, const uint8_t *p_buffer, int p_buffer_size);

public:
	void start_server();
	void push_peer_connect(int32_t p_peer_id);
	void push_peer_disconnect(int32_t p_peer_id);
	void push_packet(int32_t p_peer_id, const uint8_t *p_data, int p_len);
	bool pop_outgoing_event(int32_t &r_kind, int32_t &r_peer_id, const uint8_t *&r_ptr, int32_t &r_len);

	/* PacketPeer */
	virtual int get_available_packet_count() const override;
	virtual Error get_packet(const uint8_t **r_buffer, int &r_buffer_size) override;
	virtual Error put_packet(const uint8_t *p_buffer, int p_buffer_size) override;
	virtual int get_max_packet_size() const override;

	/* MultiplayerPeer */
	virtual void set_target_peer(int p_target_peer) override;
	virtual int get_packet_peer() const override;
	virtual TransferMode get_packet_mode() const override;
	virtual int get_packet_channel() const override;
	virtual void disconnect_peer(int p_peer_id, bool p_force = false) override;
	virtual bool is_server() const override;
	virtual bool is_server_relay_supported() const override;
	virtual void poll() override;
	virtual void close() override;
	virtual int get_unique_id() const override;
	virtual ConnectionStatus get_connection_status() const override;
};
