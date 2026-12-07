/**************************************************************************/
/*  workers_multiplayer_peer.cpp                                          */
/**************************************************************************/
/*                         This file is part of:                          */
/*                             GODOT ENGINE                               */
/*                        https://godotengine.org                         */
/**************************************************************************/

#include "workers_multiplayer_peer.h"

#include "core/io/marshalls.h"

#include <cstring>

void WorkersMultiplayerPeer::_enqueue_outgoing_packet(int32_t p_peer_id, const uint8_t *p_buffer, int p_buffer_size) {
	OutgoingEvent ev;
	ev.kind = OUTGOING_PACKET;
	ev.peer_id = p_peer_id;
	if (p_buffer_size > 0) {
		ev.data.resize(p_buffer_size);
		std::memcpy(ev.data.ptrw(), p_buffer, p_buffer_size);
	}
	outgoing_events.push_back(ev);
}

void WorkersMultiplayerPeer::start_server() {
	close();
	unique_id = TARGET_PEER_SERVER;
	connection_status = CONNECTION_CONNECTED;
}

void WorkersMultiplayerPeer::push_peer_connect(int32_t p_peer_id) {
	if (p_peer_id < 2) {
		return;
	}
	InboundEvent ev;
	ev.kind = InboundEvent::CONNECT;
	ev.peer_id = p_peer_id;
	pending_events.push_back(ev);
}

void WorkersMultiplayerPeer::push_peer_disconnect(int32_t p_peer_id) {
	InboundEvent ev;
	ev.kind = InboundEvent::DISCONNECT;
	ev.peer_id = p_peer_id;
	pending_events.push_back(ev);
}

void WorkersMultiplayerPeer::push_packet(int32_t p_peer_id, const uint8_t *p_data, int p_len) {
	if (p_len <= 0 || !p_data) {
		return;
	}
	Packet pkt;
	pkt.source = p_peer_id;
	pkt.data.resize(p_len);
	std::memcpy(pkt.data.ptrw(), p_data, p_len);
	incoming_packets.push_back(pkt);
}

bool WorkersMultiplayerPeer::pop_outgoing_event(int32_t &r_kind, int32_t &r_peer_id, const uint8_t *&r_ptr, int32_t &r_len) {
	if (outgoing_events.is_empty()) {
		r_kind = 0;
		r_peer_id = 0;
		r_ptr = nullptr;
		r_len = 0;
		return false;
	}

	popped_event = outgoing_events.front()->get();
	outgoing_events.pop_front();

	r_kind = popped_event.kind;
	r_peer_id = popped_event.peer_id;
	r_len = popped_event.data.size();
	r_ptr = r_len > 0 ? popped_event.data.ptr() : nullptr;
	return true;
}

int WorkersMultiplayerPeer::get_available_packet_count() const {
	return incoming_packets.size();
}

Error WorkersMultiplayerPeer::get_packet(const uint8_t **r_buffer, int &r_buffer_size) {
	ERR_FAIL_COND_V(get_connection_status() != CONNECTION_CONNECTED, ERR_UNCONFIGURED);

	r_buffer_size = 0;
	ERR_FAIL_COND_V(incoming_packets.is_empty(), ERR_UNAVAILABLE);

	current_packet = incoming_packets.front()->get();
	incoming_packets.pop_front();

	*r_buffer = current_packet.data.ptr();
	r_buffer_size = current_packet.data.size();
	return OK;
}

Error WorkersMultiplayerPeer::put_packet(const uint8_t *p_buffer, int p_buffer_size) {
	ERR_FAIL_COND_V(get_connection_status() != CONNECTION_CONNECTED, ERR_UNCONFIGURED);
	ERR_FAIL_COND_V(!p_buffer && p_buffer_size > 0, ERR_INVALID_PARAMETER);

	if (target_peer > 0) {
		ERR_FAIL_COND_V_MSG(!connected_peers.has(target_peer), ERR_INVALID_PARAMETER, "Peer not found: " + itos(target_peer));
		_enqueue_outgoing_packet(target_peer, p_buffer, p_buffer_size);
	} else {
		for (const int32_t &pid : connected_peers) {
			if (target_peer < 0 && pid == -target_peer) {
				continue;
			}
			_enqueue_outgoing_packet(pid, p_buffer, p_buffer_size);
		}
	}

	return OK;
}

int WorkersMultiplayerPeer::get_max_packet_size() const {
	return 1048576;
}

void WorkersMultiplayerPeer::set_target_peer(int p_target_peer) {
	target_peer = p_target_peer;
}

int WorkersMultiplayerPeer::get_packet_peer() const {
	ERR_FAIL_COND_V(incoming_packets.is_empty(), 1);
	return incoming_packets.front()->get().source;
}

MultiplayerPeer::TransferMode WorkersMultiplayerPeer::get_packet_mode() const {
	return TRANSFER_MODE_RELIABLE;
}

int WorkersMultiplayerPeer::get_packet_channel() const {
	return 0;
}

void WorkersMultiplayerPeer::disconnect_peer(int p_peer_id, bool p_force) {
	if (connected_peers.erase(p_peer_id)) {
		OutgoingEvent ev;
		ev.kind = OUTGOING_CLOSE;
		ev.peer_id = p_peer_id;
		outgoing_events.push_back(ev);
	}
}

bool WorkersMultiplayerPeer::is_server() const {
	return unique_id == TARGET_PEER_SERVER;
}

bool WorkersMultiplayerPeer::is_server_relay_supported() const {
	return true;
}

void WorkersMultiplayerPeer::poll() {
	if (connection_status != CONNECTION_CONNECTED) {
		return;
	}

	while (!pending_events.is_empty()) {
		InboundEvent ev = pending_events.front()->get();
		pending_events.pop_front();

		if (ev.kind == InboundEvent::CONNECT) {
			if (is_refusing_new_connections() || connected_peers.has(ev.peer_id)) {
				OutgoingEvent close_ev;
				close_ev.kind = OUTGOING_CLOSE;
				close_ev.peer_id = ev.peer_id;
				outgoing_events.push_back(close_ev);
				continue;
			}

			// Stock WebSocketMultiplayerPeer clients expect a 4-byte little-endian int32 peer ID first.
			uint8_t id_buf[4];
			encode_uint32(static_cast<uint32_t>(ev.peer_id), id_buf);
			_enqueue_outgoing_packet(ev.peer_id, id_buf, sizeof(id_buf));

			connected_peers.insert(ev.peer_id);
			emit_signal(SNAME("peer_connected"), ev.peer_id);
		} else if (ev.kind == InboundEvent::DISCONNECT) {
			if (connected_peers.erase(ev.peer_id)) {
				emit_signal(SNAME("peer_disconnected"), ev.peer_id);
			}
		}
	}
}

void WorkersMultiplayerPeer::close() {
	connected_peers.clear();
	pending_events.clear();
	incoming_packets.clear();
	outgoing_events.clear();
	current_packet = Packet();
	popped_event = OutgoingEvent();
	unique_id = 0;
	target_peer = 0;
	connection_status = CONNECTION_DISCONNECTED;
}

int WorkersMultiplayerPeer::get_unique_id() const {
	return unique_id;
}

MultiplayerPeer::ConnectionStatus WorkersMultiplayerPeer::get_connection_status() const {
	return connection_status;
}
