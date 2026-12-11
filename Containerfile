# FakeFish for ASRock Rack boards whose BMC has the newer AMI web interface (MegaRAC SP-X).
# Power and boot override go over IPMI, exactly as in fakefish-ipmi, so this image builds FROM
# that provider's image (ipmitool, nfs-cp, the power and boot scripts) and replaces only the
# virtual-media scripts. Build fakefish-ipmi first: `make -C ../fakefish-ipmi core build`.
ARG IPMI_IMAGE=localhost/fakefish-ipmi:latest
FROM ${IPMI_IMAGE}
USER 0
# The legacy TLS settings belong to the older web interface: not used here.
RUN rm -f /opt/fakefish/custom_scripts/bmc-legacy-openssl.cnf
COPY asrockrack_scripts/ /opt/fakefish/custom_scripts/
RUN chmod 755 /opt/fakefish/custom_scripts/*.sh && chown -R 1024 /opt/fakefish/custom_scripts
USER 1024
