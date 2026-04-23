// Build script for tonic/protobuf compilation
// Generates gRPC client code from warden.proto

fn main() {
    // Generate gRPC client code from protobuf definitions
    tonic_build::configure()
        .build_server(false)
        .build_client(true)
        .compile(
            &["../proto/warden.proto"],
            &["../proto/"],
        )
        .expect("Failed to compile proto files");

    println!("cargo:rerun-if-changed=build.rs");
    println!("cargo:rerun-if-changed=../proto/warden.proto");
}
