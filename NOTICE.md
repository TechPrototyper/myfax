# Herkunft und offene Rechtsfragen

* Der FRITZ!Box-Transport (`myfax/transports/fritzbox.py`), die Deckblatt- und Sendeberichts-Logik
  stammen aus den Faxmodulen von dmsLogics/cayadown (Stand `main` aecc570), die der Projektinhaber fuer den
  eigenen Betrieb geschrieben hat, und sind hier portiert und erweitert.
* Das Upload-Protokoll zur Box (SFF per `/cgi-bin/firmwarecfg`, Status per `fax_send.lua`) ist
  nicht von AVM dokumentiert. Es entspricht dem Vorgehen von IPPFritzFax (thilo-hub). **Dessen
  Lizenz ist vor einer kommerziellen Veroeffentlichung zu pruefen.**
* Rechte am Code, Lizenz und Vertriebsweg (Veroeffentlichung ueber das Unternehmen der
  Partnerin) sind vor dem ersten Release schriftlich zu klaeren.
