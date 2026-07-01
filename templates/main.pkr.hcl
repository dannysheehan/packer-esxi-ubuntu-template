packer {
  required_plugins {
    vsphere = {
      # v2.2.0 performs a mandatory REST API login during initial connection.
      # Standalone ESXi hosts can expose the SOAP vSphere API needed by this
      # build while returning HTTP 400 for that REST session endpoint.
      version = "= 2.1.2"
      source  = "github.com/vmware/vsphere"
    }
  }
}
