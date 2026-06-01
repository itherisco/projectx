using Sockets
using JSON

sock_path = get(ENV, "ITHERIS_SOCKET_PATH", "/run/itheris/itheris.sock")
if ispath(sock_path)
    socket = Sockets.connect(sock_path)
    heartbeat_msg = JSON.json(Dict(
        "intent" => "heartbeat",
        "target" => "warden",
        "params" => Dict("energy" => 1.0, "cycle" => 1)
    ))
    write(socket, heartbeat_msg * "\n")
    sleep(1)
    close(socket)
    println("Heartbeat sent!")
else
    println("Socket not found")
end