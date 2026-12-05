// The real transport is replaced in the tests; discovery sockets are only constructed on a device.
module.exports = { socket: { constructUDPSocketInstance: () => ({}) } };
